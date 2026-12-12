using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("Open Photo Print")]
[assembly: AssemblyProduct("Open Photo Print")]
[assembly: AssemblyVersion("1.0.0.0")]

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        bool test = args.Length == 1 && args[0] == "--self-test";
        string folder = Path.Combine(Path.GetTempPath(), "OpenPhotoPrint-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(folder);
            var assembly = Assembly.GetExecutingAssembly();
            foreach (string name in new[] { "OpenPhotoPrint.ps1", "Photo.ps1", "PhotoTone.cs", "PhotoPdf.cs", "PhotoMedia.cs", "Cloud.xaml", "Dashboard.xaml", "Document.xaml", "printer.png" })
            {
                using (Stream source = assembly.GetManifestResourceStream(name))
                using (var file = new FileStream(Path.Combine(folder, name), FileMode.CreateNew, FileAccess.Write))
                    source.CopyTo(file);
            }
            var start = new ProcessStartInfo {
                FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                WorkingDirectory = folder,
                Arguments = "-NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File OpenPhotoPrint.ps1" + (test ? " -SelfTest" : ""),
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardError = true
            };
            using (var child = Process.Start(start))
            {
                string error = child.StandardError.ReadToEnd();
                child.WaitForExit();
                if (child.ExitCode != 0) throw new InvalidOperationException(String.IsNullOrWhiteSpace(error) ? "The application could not start." : error);
            }
            return 0;
        }
        catch (Exception ex)
        {
            if (test) Console.Error.WriteLine(ex.Message);
            else MessageBox.Show(ex.Message, "Open Photo Print", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
        finally
        {
            try { if (Directory.Exists(folder)) Directory.Delete(folder, true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
