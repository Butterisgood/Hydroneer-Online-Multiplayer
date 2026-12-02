"""Steamworks packet adapter for the private Spacewar prototype (64-bit Windows)."""
import ctypes as c
import os
from pathlib import Path

CHANNEL = 7241
PACKET_MAX = 65536
U64 = c.c_uint64
U32 = c.c_uint32
PTR = c.c_void_p


class Callback(c.Structure):
    _fields_ = [("vtable", PTR), ("flags", c.c_ubyte), ("event", c.c_int)]


class SteamPackets:
    def __init__(self, game_root, app_folder, allowed_peer=None, *, channels=None):
        self.send_channel, self.receive_channel = channels or (CHANNEL, CHANNEL)
        dll = Path(game_root) / "Engine/Binaries/ThirdParty/Steamworks/Steamv147/Win64/steam_api64.dll"
        if not dll.is_file():
            raise RuntimeError("Hydroneer's Steamworks DLL is missing. Choose Radmin / LAN to use the direct connection.")
        self.lib = c.CDLL(str(dll))
        self.folder = Path(app_folder)
        self.folder.mkdir(exist_ok=True, parents=True)
        (self.folder / "steam_appid.txt").write_bytes(b"480\n")
        # FriendSession is a separate process; give only this helper Spacewar context.
        previous = Path.cwd()
        os.chdir(self.folder)
        try:
            os.environ["SteamAppId"] = os.environ["SteamGameId"] = "480"
            if not self.bind("SteamAPI_Init", c.c_bool)():
                raise RuntimeError("Steam could not start Spacewar. Sign in to Steam or select Radmin / LAN.")
        finally:
            os.chdir(previous)
        self.callback = None
        try:
            get_user = self.bind("SteamAPI_GetHSteamUser", c.c_int)()
            lookup = self.bind("SteamInternal_FindOrCreateUserInterface", PTR, c.c_int, c.c_char_p)
            def interface(*versions):
                for version in versions:
                    handle = lookup(get_user, version.encode("ascii"))
                    if handle:
                        return handle
                raise RuntimeError("Missing Steamworks interface: " + versions[0])
            utils = interface("SteamUtils009", "SteamUtils008")
            if self.bind("SteamAPI_ISteamUtils_GetAppID", U32, PTR)(utils) != 480:
                raise RuntimeError("Steam initialized with the wrong app ID.")
            user = interface("SteamUser020", "SteamUser019")
            self.identity = self.bind("SteamAPI_ISteamUser_GetSteamID", U64, PTR)(user)
            if not self.identity:
                raise RuntimeError("Steam is offline.")
            if allowed_peer == self.identity and channels is None:
                raise RuntimeError("This invite belongs to your Steam account. Launch the managed local Steam test to join on this PC.")
            if channels and allowed_peer not in (None, self.identity):
                raise RuntimeError("The local Steam test requires all clients to use the same Steam account.")
            self.network = interface("SteamNetworking005", "SteamNetworking006")
            self.send_packet = self.bind("SteamAPI_ISteamNetworking_SendP2PPacket", c.c_bool, PTR, U64, PTR, U32, c.c_int, c.c_int)
            self.read_packet = self.bind("SteamAPI_ISteamNetworking_ReadP2PPacket", c.c_bool, PTR, PTR, U32, c.POINTER(U32), c.POINTER(U64), c.c_int)
            self.accept = self.bind("SteamAPI_ISteamNetworking_AcceptP2PSessionWithUser", c.c_bool, PTR, U64)
            friends = interface("SteamFriends017", "SteamFriends015")
            relationship = self.bind("SteamAPI_ISteamFriends_GetFriendRelationship", c.c_int, PTR, U64)
            self.pump = self.bind("SteamAPI_RunCallbacks", None)
            self.buffer = c.create_string_buffer(PACKET_MAX)
            def requested(_, param):
                peer = c.cast(param, c.POINTER(U64))[0]
                expected = allowed_peer if allowed_peer else self.identity if channels else None
                if peer == expected or (expected is None and relationship(friends,peer) == 3):
                    accepted = self.accept(self.network,peer)
                    self.note('Steam session request accepted' if accepted else 'Steam rejected session acceptance')
                else:
                    self.note('Steam session request declined by friendship check')
            # MSVC places the four-argument Run overload before the ordinary event.
            self.methods = (c.CFUNCTYPE(None,PTR,PTR,c.c_bool,U64)(lambda obj,param,failed,call: requested(obj,param) if not failed else None),
                            c.CFUNCTYPE(None,PTR,PTR)(requested),
                            c.CFUNCTYPE(c.c_int,PTR)(lambda _: 8))
            self.table = (PTR*3)(*(c.cast(fn,PTR) for fn in self.methods))
            cb = Callback(c.cast(self.table,PTR),0,1202)
            self.bind("SteamAPI_RegisterCallback",None,PTR,c.c_int)(c.byref(cb),1202)
            self.callback = cb
            self.note('Steam initialized; role=' + ('guest' if allowed_peer else 'host'))
        except BaseException:
            self.close()
            raise

    def note(self, message):
        try:
            with (self.folder.parent/"steam-handshake.log").open("a",encoding="utf-8") as log:
                log.write(message+"\n")
        except OSError:
            pass

    def connection_state(self, peer):
        state = c.create_string_buffer(32)
        query = self.bind("SteamAPI_ISteamNetworking_GetP2PSessionState",c.c_bool,PTR,U64,PTR)
        if not query(self.network,peer,state):
            return "Steam has no session for this peer"
        active,connecting,error,relay = state.raw[:4]
        return f"Steam state active={active} connecting={connecting} error={error} relay={relay}"

    def bind(self, name, result, *args):
        fn = getattr(self.lib,name)
        fn.argtypes, fn.restype = args, result
        return fn

    def send(self, peer, payload, reliable=True, *, channel=None):
        channel = self.send_channel if channel is None else channel
        return self.send_packet(self.network, peer, payload, len(payload), 2 if reliable else 0, channel)

    def receive(self, *, channel=None):
        channel = self.receive_channel if channel is None else channel
        size, peer = U32(), U64()
        if self.read_packet(self.network, self.buffer, PACKET_MAX, c.byref(size), c.byref(peer), channel):
            return peer.value, self.buffer.raw[:size.value]

    def close(self):
        if self.callback is not None:
            self.bind("SteamAPI_UnregisterCallback",None,PTR)(c.byref(self.callback))
            self.callback = None
        self.bind("SteamAPI_Shutdown",None)()
