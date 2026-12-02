using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

[assembly: AssemblyTitle("Hydroneer Multiplayer Setup")]
[assembly: AssemblyProduct("Hydroneer Multiplayer")]
[assembly: AssemblyVersion("0.3.0.0")]
[assembly: AssemblyFileVersion("0.3.0.0")]
[assembly: AssemblyInformationalVersion("0.3.0")]

internal static class Installer
{
    static string staging;
    static readonly string powerShell = Path.Combine(Environment.SystemDirectory,
        @"WindowsPowerShell\v1.0\powershell.exe");

    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            if (args.Length != 0)
            {
                Stage();
                if (args.Length == 2 && args[0] == "--install") { Install(args[1]); return 0; }
                if (args.Length == 2 && args[0] == "--game-only") { RunSetup("-GameOnly -GameRoot " + Quote(args[1])); return 0; }
                throw new ArgumentException("Expected --install followed by the Hydroneer folder.");
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            using (var form = new SetupForm()) Application.Run(form);
            return 0;
        }
        catch (Exception e)
        {
            if (args.Length == 0) MessageBox.Show(e.Message, "Hydroneer Multiplayer", MessageBoxButtons.OK, MessageBoxIcon.Error);
            else Console.Error.WriteLine(e.Message);
            return 1;
        }
        finally
        {
            if (staging != null && Directory.Exists(staging))
            {
                // This is the specific random directory we created for this process.
                try { Directory.Delete(staging, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            }
        }
    }

    internal static void Stage()
    {
        staging = Path.Combine(Path.GetTempPath(), "Hydroneer-Setup-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(staging);
        string prefix = staging + Path.DirectorySeparatorChar;
        using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("payload.zip"))
        using (var zip = new ZipArchive(stream, ZipArchiveMode.Read))
        {
            foreach (var entry in zip.Entries)
            {
                string destination = Path.GetFullPath(Path.Combine(staging, entry.FullName));
                if (!destination.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Invalid setup payload.");
                Directory.CreateDirectory(Path.GetDirectoryName(destination));
                using (var input = entry.Open())
                using (var output = new FileStream(destination, FileMode.CreateNew)) input.CopyTo(output);
            }
        }
    }

    static string Quote(string text)
    {
        if (text.IndexOf('"') >= 0 || text.IndexOf('\0') >= 0) throw new ArgumentException("The folder contains an invalid character.");
        return "\"" + text.TrimEnd('\\') + "\"";
    }

    internal static string Detect()
    {
        return RunSetup("-DetectOnly").Trim();
    }

    static string RunSetup(string args)
    {
        var start = new ProcessStartInfo(powerShell, "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File " +
            Quote(Path.Combine(staging, "Setup.ps1")) + " " + args);
        start.UseShellExecute = false;
        start.CreateNoWindow = true;
        start.RedirectStandardOutput = true;
        start.RedirectStandardError = true;
        start.StandardOutputEncoding = Encoding.UTF8;
        start.StandardErrorEncoding = Encoding.UTF8;
        start.EnvironmentVariables.Remove("PSModulePath");
        start.WorkingDirectory = staging;
        using (var proc = Process.Start(start))
        {
            var output = proc.StandardOutput.ReadToEndAsync();
            var error = proc.StandardError.ReadToEndAsync();
            proc.WaitForExit();
            if (proc.ExitCode == 5) throw new UnauthorizedAccessException();
            if (proc.ExitCode != 0)
            {
                string message = error.Result.Trim();
                if (message.Length == 0) message = output.Result.Trim();
                throw new IOException(message.Length > 0 ? message : "Setup did not complete.");
            }
            return output.Result;
        }
    }

    internal static void Install(string path)
    {
        path = Path.GetFullPath(path.Trim().Trim('"'));
        if (!File.Exists(Path.Combine(path, @"Mining\Binaries\Win64\Mining-Win64-Shipping.exe")))
            throw new DirectoryNotFoundException("Choose the Hydroneer folder from Steam > Manage > Browse local files.");
        var args = "-GameRoot " + Quote(path);
        try { RunSetup(args); }
        catch (UnauthorizedAccessException)
        {
            // Only the game installation needs elevation. The elevated copy extracts
            // its own embedded payload rather than executing the original user's files.
            var start = new ProcessStartInfo(Assembly.GetExecutingAssembly().Location, "--game-only " + Quote(path));
            start.UseShellExecute = true;
            start.Verb = "runas";
            using (var child = Process.Start(start))
            {
                child.WaitForExit();
                if (child.ExitCode != 0) throw new IOException("Windows could not update the selected game folder.");
            }
            RunSetup(args + " -UserOnly");
        }
    }
}

internal sealed class SetupForm : Form
{
    readonly TextBox folder = new TextBox();
    readonly Button browse = new Button();
    readonly Button install = new Button();
    readonly Label status = new Label();
    bool working;
    bool complete;

    internal SetupForm()
    {
        Text = "Hydroneer Multiplayer Setup";
        Font = new Font("Segoe UI", 10f);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(624, 306);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Color.White;
        var title = new Label { Text = "Hydroneer Multiplayer", Font = new Font("Segoe UI Semibold", 20),
            Location = new Point(24, 18), Size = new Size(578, 46), ForeColor = Color.FromArgb(28,47,56) };
        var desc = new Label { Text = "Install the mod for your Steam copy of Hydroneer.",
            Location = new Point(26,69), Size = new Size(572,26) };
        var label = new Label { Text = "Hydroneer game folder", Location = new Point(26,113), AutoSize = true };
        folder.SetBounds(26,140,464,30);
        browse.Text = "Browse…";
        browse.SetBounds(502,137,94,32);
        browse.Click += delegate {
            using (var dialog = new FolderBrowserDialog())
            {
                dialog.Description = "Choose the Hydroneer folder from Steam > Manage > Browse local files.";
                dialog.ShowNewFolderButton = false;
                if (Directory.Exists(folder.Text)) dialog.SelectedPath = folder.Text;
                if (dialog.ShowDialog(this) == DialogResult.OK) folder.Text = dialog.SelectedPath;
            }
        };
        status.SetBounds(26,184,572,60);
        status.Text = "Looking for Hydroneer in your Steam libraries…";
        install.SetBounds(469,250,127,38);
        install.Text = "Install";
        install.Enabled = false;
        install.Click += async delegate {
            if (complete) { Close(); return; }
            string selected = folder.Text;
            if (String.IsNullOrWhiteSpace(selected)) { status.Text = "Browse to your Hydroneer game folder or paste its path."; folder.Focus(); return; }
            Busy(true);
            status.Text = "Installing multiplayer files…";
            try {
                await Task.Run(delegate { Installer.Install(selected); });
                complete = true;
                status.Text = "Installed. Start Hydroneer from Steam and select Multiplayer on the title screen.";
                install.Text = "Finish";
            } catch (Exception e) { ShowFailure(e); }
            finally { Busy(false); }
        };
        Controls.AddRange(new Control[] { title, desc, label, folder, browse, status, install });
        AcceptButton = install;
        Shown += async delegate {
            Busy(true);
            try {
                var found = await Task.Run(delegate { Installer.Stage(); return Installer.Detect(); });
                folder.Text = found;
                status.Text = found.Length == 0 ? "Browse to the game folder or paste its path from Steam > Manage > Browse local files." : "You can choose another Steam installation here.";
            } catch (Exception e) { ShowFailure(e); }
            finally { Busy(false); }
        };
        FormClosing += delegate(object sender, FormClosingEventArgs e) { if (working) e.Cancel = true; };
    }

    void Busy(bool enabled)
    {
        working = enabled;
        folder.Enabled = browse.Enabled = !enabled && !complete;
        install.Enabled = !enabled;
        UseWaitCursor = enabled;
    }

    void ShowFailure(Exception e)
    {
        if (e is Win32Exception && ((Win32Exception)e).NativeErrorCode == 1223)
            status.Text = "Windows permission was declined. Click Install to try again.";
        else {
            status.Text = "Setup could not finish. Check the game folder, then try again.";
            MessageBox.Show(this,e.Message,"Hydroneer Multiplayer Setup", MessageBoxButtons.OK,MessageBoxIcon.Warning);
        }
    }
}
