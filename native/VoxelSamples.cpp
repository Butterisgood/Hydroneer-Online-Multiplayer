// Hydroneer UE4.26, UE4SS 3.0.1, Win64. A narrow adapter for the voxel
// plugin's GetVoxelsValueAndMaterial. Each footprint takes one reflected
// call and one voxel data read lock.
#include <windows.h>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>
#include <algorithm>
#include <cmath>
#include <unordered_map>

namespace {
using FindObject = void* (*)(void*, void*, const wchar_t*, bool);
using ProcessEvent = void (*)(void*, void*, void*);
struct Position { int32_t x, y, z; };
template <class T> struct Array { T* data; int32_t size, capacity; };
struct Sample { Position pos; float value; uint8_t material[8]; };
struct Query { Array<Sample> result; void* world; Array<Position> positions; };
struct WeakObject { int32_t index, serial; };
static_assert(sizeof(Sample)==24 && sizeof(Query)==40 && offsetof(Query,world)==16);
bool readPatch(const std::filesystem::path& folder) {
    std::ifstream request(folder / "voxel.query");
    std::string name;
    Position center{};
    Position radius{};
    if (!(request >> name >> center.x >> center.y >> center.z >> radius.x) ||
        name.size() > 96 ||
        name.rfind("BP_HydroVoxelWorld", 0) != 0 ||
        name.find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_") != std::string::npos)
        return false;
    radius.y = radius.z = radius.x;
    request >> std::ws;
    if (!request.eof() && !(request >> radius.y >> radius.z)) return false;
    for (int n : {radius.x, radius.y, radius.z}) if (n < 0 || n > 34) return false;
    for (int n : {center.x, center.y, center.z}) if (n < -65536 || n > 65536) return false;
    const auto loader = GetModuleHandleW(L"UE4SS.dll");
    if (!loader) return false;
    static const auto find = reinterpret_cast<FindObject>(GetProcAddress(loader,
        "?StaticFindObject_InternalSlow@UObjectGlobals@Unreal@RC@@YAPEAVUObject@23@PEAVUClass@23@PEAV423@PEB_W_N@Z"));
    static const auto invoke = reinterpret_cast<ProcessEvent>(GetProcAddress(loader,
        "?ProcessEvent@UObject@Unreal@RC@@QEAAXPEAVUFunction@23@PEAX@Z"));
    static const auto release = reinterpret_cast<void(*)(void*)>(GetProcAddress(loader,
        "?Free@FMemory@Unreal@RC@@SAXPEAX@Z"));
    static const auto assign = reinterpret_cast<void(*)(WeakObject*,void*)>(GetProcAddress(loader,
        "??4FWeakObjectPtr@Unreal@RC@@QEAAXPEAVUObject@12@@Z"));
    static const auto resolve = reinterpret_cast<void*(*)(const WeakObject*)>(GetProcAddress(loader,
        "?Get@FWeakObjectPtr@Unreal@RC@@QEBAPEAVUObject@23@XZ"));
    if (!find || !invoke || !release || !assign || !resolve) return false;
    // Native class defaults and registered functions persist for the process.
    // Level actors can be collected on travel; keep only their engine weak handles.
    static void* data = find(nullptr,nullptr,L"/Script/Voxel.Default__VoxelDataTools",false);
    static void* getValue = find(nullptr,nullptr,L"/Script/Voxel.VoxelDataTools:GetVoxelsValueAndMaterial",false);
    static std::unordered_map<std::string,WeakObject> plots;
    const auto it=plots.find(name);
    void* world=it==plots.end() ? nullptr : resolve(&it->second);
    if (!world) {
        const std::wstring path=L"/Game/Levels/L_GameWorld.L_GameWorld:PersistentLevel." + std::wstring(name.begin(),name.end());
        world=find(nullptr,nullptr,path.c_str(),false);
        if (world) assign(&plots[name],world);
    }
    if (!world || !data || !getValue) return false;
    const Position dims{radius.x*2+1, radius.y*2+1, radius.z*2+1};
    const int count = dims.x*dims.y*dims.z;
    std::vector<Position> points;
    points.reserve(count);
    for (int z=center.z-radius.z; z<=center.z+radius.z; ++z)
        for (int y=center.y-radius.y; y<=center.y+radius.y; ++y)
            for (int x=center.x-radius.x; x<=center.x+radius.x; ++x) points.push_back({x,y,z});
    std::vector<float> densities(count,1.0f);
    Query q{{},world,{points.data(),count,count}};
    invoke(data,getValue,&q);
    bool valid=q.result.size>=0 && q.result.size<=count && (!q.result.size || q.result.data);
    for (int i=0;valid && i<q.result.size;++i) {
        const auto& s=q.result.data[i];
        const int x=s.pos.x-center.x+radius.x,y=s.pos.y-center.y+radius.y,z=s.pos.z-center.z+radius.z;
        valid=x>=0 && y>=0 && z>=0 && x<dims.x && y<dims.y && z<dims.z && std::isfinite(s.value) && std::abs(s.value)<=1.0f;
        if (valid) densities[x+dims.x*(y+dims.y*z)]=s.value;
    }
    if (q.result.data) release(q.result.data);
    if (!valid) return false;
    std::ofstream result(folder / "voxel.values",std::ios::binary | std::ios::trunc);
    result.write(reinterpret_cast<const char*>(densities.data()), densities.size()*sizeof(float));
    return result.good();
}
}
// Lua C function called on the game thread only. Paths and UFunctions are fixed.
// Lua owns the request/response files. Each client has its own private directory.
extern "C" __declspec(dllexport) int sample_plot(void*) {
    const wchar_t* session = _wgetenv(L"HYDRONEER_DIAGNOSTICS_DIR");
    if (session) {
        try { readPatch(session); } catch (...) { /* Lua checks the exact output size. */ }
    }
    return 0;
}
