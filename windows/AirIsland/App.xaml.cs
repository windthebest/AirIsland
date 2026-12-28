using System;
using System.Threading;
using System.Windows;
using AirIsland.Models;
using AirIsland.Services;
using AirIsland.UI;

namespace AirIsland
{
    public partial class App : Application
    {
        private Mutex? _singleInstanceMutex;
        private IslandWindow? _islandWindow;
        private TrayManager? _trayManager;

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);

            _singleInstanceMutex = new Mutex(true, "Local\\AirIsland_SingleInstance_x64", out bool createdNew);
            if (!createdNew)
            {
                Shutdown();
                return;
            }

            var settings = AppSettings.Load();
            _islandWindow = new IslandWindow(settings);
            _islandWindow.Show();

            _trayManager = new TrayManager(_islandWindow, settings);
        }

        protected override void OnExit(ExitEventArgs e)
        {
            _trayManager?.Dispose();
            _islandWindow?.DisposeResources();
            _singleInstanceMutex?.ReleaseMutex();
            _singleInstanceMutex?.Dispose();
            base.OnExit(e);
        }
    }
}
