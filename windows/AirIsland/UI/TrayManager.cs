using System;
using System.Drawing;
using System.Windows;
using AirIsland.Models;
using AirIsland.Services;
using Forms = System.Windows.Forms;

namespace AirIsland.UI
{
    public sealed class TrayManager : IDisposable
    {
        private readonly IslandWindow _island;
        private readonly AppSettings _settings;
        private readonly Forms.NotifyIcon _notifyIcon;
        private readonly Forms.ToolStripMenuItem _hoverItem;
        private readonly Forms.ToolStripMenuItem _startupItem;
        private PositionSizeWindow? _positionWindow;

        public TrayManager(IslandWindow island, AppSettings settings)
        {
            _island = island;
            _settings = settings;

            _notifyIcon = new Forms.NotifyIcon
            {
                Text = "AirIsland",
                Icon = LoadTrayIcon(),
                Visible = true
            };

            var menu = new Forms.ContextMenuStrip();
            menu.Items.Add("Toggle Dynamic Island", null, (_, _) => OnUi(() => _island.ToggleExpanded()));
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add("Start 5m Timer", null, (_, _) => OnUi(() => _island.StartQuickTimer(5, "Timer")));
            menu.Items.Add("Start 25m Focus", null, (_, _) => OnUi(() => _island.StartQuickTimer(25, "Focus")));
            menu.Items.Add("Start Stopwatch", null, (_, _) => OnUi(() => _island.StartStopwatchFromMenu()));
            menu.Items.Add("Open Windows Clock", null, (_, _) => NativeInterop.OpenWindowsClock());
            menu.Items.Add("Open Drop Shelf", null, (_, _) => OnUi(() => _island.OpenDropShelf()));
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add("Preview Charging Pill", null, (_, _) => OnUi(() => _island.PreviewChargingAlert()));
            menu.Items.Add("Preview Audio Output Pill", null, (_, _) => OnUi(() => _island.PreviewAudioAlert()));
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add("Position & Size...", null, (_, _) => OnUi(ShowPositionWindow));
            menu.Items.Add("Reset to Default", null, (_, _) => OnUi(() => _island.ResetPositionAndSize()));
            menu.Items.Add(new Forms.ToolStripSeparator());

            _hoverItem = new Forms.ToolStripMenuItem("Hover to Open Island")
            {
                Checked = _settings.HoverToExpand,
                CheckOnClick = true
            };
            _hoverItem.Click += (_, _) => OnUi(() =>
            {
                _settings.HoverToExpand = _hoverItem.Checked;
                _settings.Save();
            });
            menu.Items.Add(_hoverItem);

            _startupItem = new Forms.ToolStripMenuItem("Launch at Startup")
            {
                Checked = AppSettings.IsLaunchAtStartupEnabled(),
                CheckOnClick = true
            };
            _startupItem.Click += (_, _) =>
            {
                AppSettings.SetLaunchAtStartup(_startupItem.Checked);
                _startupItem.Checked = AppSettings.IsLaunchAtStartupEnabled();
            };
            menu.Items.Add(_startupItem);

            menu.Items.Add("Re-center at Top", null, (_, _) => OnUi(() => _island.RecenterAtTop()));
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add("Quit AirIsland", null, (_, _) => OnUi(() => Application.Current.Shutdown()));

            _notifyIcon.ContextMenuStrip = menu;
            _notifyIcon.DoubleClick += (_, _) => OnUi(() => _island.ToggleExpanded());

            _island.OpenPositionWindowRequested += () => OnUi(ShowPositionWindow);
        }

        private void ShowPositionWindow()
        {
            if (_positionWindow == null)
            {
                _positionWindow = new PositionSizeWindow(_island);
            }
            _positionWindow.SyncFromIsland();
            _positionWindow.Show();
            _positionWindow.Activate();
        }

        private static void OnUi(Action action)
        {
            Application.Current?.Dispatcher.BeginInvoke(action);
        }

        private static Icon LoadTrayIcon()
        {
            try
            {
                var uri = new Uri("pack://application:,,,/Assets/AppIcon.ico");
                var info = Application.GetResourceStream(uri);
                if (info?.Stream != null)
                {
                    return new Icon(info.Stream);
                }
            }
            catch
            {
                // Fallback to system application icon
            }
            return SystemIcons.Application;
        }

        public void Dispose()
        {
            _positionWindow?.Close();
            _notifyIcon.Visible = false;
            _notifyIcon.Dispose();
        }
    }
}
