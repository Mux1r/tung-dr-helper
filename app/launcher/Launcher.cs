using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows.Forms;

namespace TungDrHelperLauncher
{
    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            try
            {
                string baseDir = AppDomain.CurrentDomain.BaseDirectory;
                string ps1 = Path.Combine(baseDir, @"app\童童醫師助手.ps1");
                if (!File.Exists(ps1))
                {
                    MessageBox.Show(
                        "找不到主程式：app\\童童醫師助手.ps1\n請確認「童童醫師助手.exe」與 app 資料夾放在同一層。",
                        "童童醫師助手",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error
                    );
                    return;
                }

                var sb = new StringBuilder();
                sb.Append("-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File \"");
                sb.Append(ps1.Replace("\"", "\\\""));
                sb.Append("\"");
                if (args != null)
                {
                    foreach (string a in args)
                    {
                        if (string.IsNullOrEmpty(a)) continue;
                        sb.Append(' ');
                        if (a.IndexOf(' ') >= 0 || a.IndexOf('"') >= 0)
                        {
                            sb.Append('"').Append(a.Replace("\"", "\\\"")).Append('"');
                        }
                        else
                        {
                            sb.Append(a);
                        }
                    }
                }

                var psi = new ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = sb.ToString(),
                    WorkingDirectory = baseDir,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WindowStyle = ProcessWindowStyle.Hidden
                };
                Process.Start(psi);
            }
            catch (Exception ex)
            {
                MessageBox.Show(
                    "啟動童童醫師助手失敗：\n" + ex.Message,
                    "童童醫師助手",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error
                );
            }
        }
    }
}
