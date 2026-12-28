using System;
using System.IO;
using System.Text.Json;
using Microsoft.Win32;

namespace AirIsland.Models
{
    public sealed class AppSettings
    {
        public bool HoverToExpand { get; set; } = false;
        public bool ShowVolumeHUD { get; set; } = true;
        public double OffsetX { get; set; } = 0.0;
        public double OffsetY { get; set; } = 0.0;
        public double IslandScale { get; set; } = 1.0;

        private const string RunRegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RunValueName = "AirIsland";

        private static string SettingsPath
        {
            get
            {
                string appData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                return Path.Combine(appData, "AirIsland", "settings.json");
            }
        }

        public static AppSettings Load()
        {
            try
            {
                string path = SettingsPath;
                if (File.Exists(path))
                {
                    string json = File.ReadAllText(path);
                    var loaded = JsonSerializer.Deserialize<AppSettings>(json);
                    if (loaded != null)
                    {
                        loaded.IslandScale = Math.Clamp(loaded.IslandScale, 0.75, 1.40);
                        return loaded;
                    }
                }
            }
            catch
            {
                // Use defaults on corrupt or missing settings
            }
            return new AppSettings();
        }

        public void Save()
        {
            try
            {
                string path = SettingsPath;
                string? dir = Path.GetDirectoryName(path);
                if (!string.IsNullOrEmpty(dir))
                {
                    Directory.CreateDirectory(dir);
                }
                string json = JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true });
                File.WriteAllText(path, json);
            }
            catch
            {
                // Ignore transient file I/O errors
            }
        }

        public static bool IsLaunchAtStartupEnabled()
        {
            try
            {
                using RegistryKey? key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, false);
                return key?.GetValue(RunValueName) is string val && !string.IsNullOrWhiteSpace(val);
            }
            catch
            {
                return false;
            }
        }

        public static void SetLaunchAtStartup(bool enabled)
        {
            try
            {
                using RegistryKey? key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, true);
                if (key == null) return;

                if (enabled)
                {
                    string? exePath = Environment.ProcessPath;
                    if (!string.IsNullOrWhiteSpace(exePath))
                    {
                        key.SetValue(RunValueName, $"\"{exePath}\"");
                    }
                }
                else
                {
                    key.DeleteValue(RunValueName, false);
                }
            }
            catch
            {
                // Ignore registry access failures
            }
        }
    }
}
