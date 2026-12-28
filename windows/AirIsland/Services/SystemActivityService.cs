using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Media;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;

namespace AirIsland.Services
{
    public sealed class BatteryState
    {
        public int Percentage { get; init; } = 100;
        public bool IsPluggedIn { get; init; }
        public bool IsCharging { get; init; }
        public bool HasBattery { get; init; } = true;
        public bool IsLow => HasBattery && !IsPluggedIn && Percentage <= 20;
    }

    public sealed class WindowsBatteryMonitor : IDisposable
    {
        private readonly DispatcherTimer _timer;
        private bool _initialized;

        public BatteryState Current { get; private set; } = new BatteryState();
        public event Action<BatteryState>? PowerAlertTriggered;

        public WindowsBatteryMonitor()
        {
            Refresh(notify: false);
            _initialized = true;

            SystemEvents.PowerModeChanged += OnPowerModeChanged;
            _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(3.0) };
            _timer.Tick += (_, _) => Refresh(notify: true);
            _timer.Start();
        }

        private void OnPowerModeChanged(object? sender, PowerModeChangedEventArgs e)
        {
            Application.Current?.Dispatcher.BeginInvoke(() => Refresh(notify: true));
        }

        private void Refresh(bool notify)
        {
            if (!NativeInterop.GetSystemPowerStatus(out var st)) return;

            bool hasBattery = (st.BatteryFlag & 128) == 0 && st.BatteryLifePercent <= 100;
            int pct = hasBattery ? Math.Clamp((int)st.BatteryLifePercent, 0, 100) : 100;
            bool plugged = st.ACLineStatus == 1;
            bool charging = (st.BatteryFlag & 8) != 0;

            var next = new BatteryState
            {
                Percentage = pct,
                IsPluggedIn = plugged,
                IsCharging = charging,
                HasBattery = hasBattery
            };

            bool plugChanged = next.IsPluggedIn != Current.IsPluggedIn;
            bool enteredLow = !Current.IsLow && next.IsLow;
            Current = next;

            if (notify && _initialized && hasBattery && (plugChanged || enteredLow))
            {
                PowerAlertTriggered?.Invoke(next);
            }
        }

        public void Dispose()
        {
            _timer.Stop();
            SystemEvents.PowerModeChanged -= OnPowerModeChanged;
        }
    }

    public sealed class LiveTimerService : IDisposable
    {
        private readonly DispatcherTimer _tickTimer;

        public string Label { get; private set; } = "Timer";
        public int TotalSeconds { get; private set; }
        public int RemainingSeconds { get; private set; }
        public bool IsRunning { get; private set; }
        public bool IsPaused { get; private set; }
        public bool IsActive => IsRunning || IsPaused;
        public double Progress => TotalSeconds > 0 ? Math.Clamp((double)RemainingSeconds / TotalSeconds, 0, 1) : 0;

        public event Action? StateChanged;
        public event Action<string>? TimerFinished;

        public LiveTimerService()
        {
            _tickTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.0) };
            _tickTimer.Tick += OnTick;
        }

        public string FormattedRemaining
        {
            get
            {
                int hrs = RemainingSeconds / 3600;
                int mins = (RemainingSeconds % 3600) / 60;
                int secs = RemainingSeconds % 60;
                return hrs > 0 ? $"{hrs}:{mins:D2}:{secs:D2}" : $"{mins}:{secs:D2}";
            }
        }

        public void Start(int minutes, string label = "Timer")
        {
            _tickTimer.Stop();
            Label = label;
            TotalSeconds = Math.Max(1, minutes * 60);
            RemainingSeconds = TotalSeconds;
            IsRunning = true;
            IsPaused = false;
            _tickTimer.Start();
            StateChanged?.Invoke();
        }

        public void TogglePause()
        {
            if (!IsActive) return;
            if (IsRunning)
            {
                _tickTimer.Stop();
                IsRunning = false;
                IsPaused = true;
            }
            else
            {
                IsRunning = true;
                IsPaused = false;
                _tickTimer.Start();
            }
            StateChanged?.Invoke();
        }

        public void AddMinute()
        {
            if (!IsActive) return;
            TotalSeconds += 60;
            RemainingSeconds += 60;
            StateChanged?.Invoke();
        }

        public void Stop()
        {
            _tickTimer.Stop();
            IsRunning = false;
            IsPaused = false;
            RemainingSeconds = 0;
            TotalSeconds = 0;
            StateChanged?.Invoke();
        }

        private void OnTick(object? sender, EventArgs e)
        {
            if (!IsRunning) return;
            if (RemainingSeconds > 1)
            {
                RemainingSeconds--;
                StateChanged?.Invoke();
            }
            else
            {
                string doneLabel = Label;
                Stop();
                SystemSounds.Exclamation.Play();
                TimerFinished?.Invoke(doneLabel);
            }
        }

        public void Dispose() => _tickTimer.Stop();
    }

    public sealed class LiveStopwatchService
    {
        private readonly Stopwatch _sw = new Stopwatch();
        private double _lapBaseSeconds;
        private readonly List<double> _laps = new List<double>();

        public bool IsRunning => _sw.IsRunning;
        public bool IsPaused => !_sw.IsRunning && _sw.Elapsed.TotalMilliseconds > 5;
        public bool IsActive => IsRunning || IsPaused;
        public double TotalElapsedSeconds => _sw.Elapsed.TotalSeconds;
        public double CurrentLapSeconds => Math.Max(0, TotalElapsedSeconds - _lapBaseSeconds);
        public IReadOnlyList<double> Laps => _laps;
        public int CurrentLapNumber => _laps.Count + 1;

        public event Action? StateChanged;

        public void StartOrToggle()
        {
            if (_sw.IsRunning) _sw.Stop();
            else _sw.Start();
            StateChanged?.Invoke();
        }

        public void Lap()
        {
            if (!IsActive) return;
            double now = TotalElapsedSeconds;
            double lapDur = Math.Max(0, now - _lapBaseSeconds);
            _laps.Add(lapDur);
            _lapBaseSeconds = now;
            StateChanged?.Invoke();
        }

        public void Reset()
        {
            _sw.Reset();
            _lapBaseSeconds = 0;
            _laps.Clear();
            StateChanged?.Invoke();
        }

        public static string FormatCompact(double seconds)
        {
            double clamped = Math.Max(0, seconds);
            int hrs = (int)clamped / 3600;
            int mins = ((int)clamped % 3600) / 60;
            int secs = (int)clamped % 60;
            int tenths = (int)((clamped - Math.Floor(clamped)) * 10.0);
            return hrs > 0 ? $"{hrs}:{mins:D2}:{secs:D2}" : $"{mins:D2}:{secs:D2}.{tenths}";
        }

        public static string FormatDetailed(double seconds)
        {
            double clamped = Math.Max(0, seconds);
            int hrs = (int)clamped / 3600;
            int mins = ((int)clamped % 3600) / 60;
            int secs = (int)clamped % 60;
            int centis = (int)((clamped - Math.Floor(clamped)) * 100.0);
            return hrs > 0 ? $"{hrs}:{mins:D2}:{secs:D2}.{centis / 10}" : $"{mins:D2}:{secs:D2}.{centis:D2}";
        }
    }

    public sealed class ShelfFileItem
    {
        public string FullPath { get; }
        public string Name { get; }
        public BitmapSource? Icon { get; }

        public ShelfFileItem(string path)
        {
            FullPath = path;
            Name = Path.GetFileName(path.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            if (string.IsNullOrEmpty(Name)) Name = path;
            Icon = ExtractFileIcon(path);
        }

        private static BitmapSource? ExtractFileIcon(string path)
        {
            try
            {
                if (File.Exists(path))
                {
                    using Icon? sysIcon = System.Drawing.Icon.ExtractAssociatedIcon(path);
                    if (sysIcon != null)
                    {
                        var src = Imaging.CreateBitmapSourceFromHIcon(
                            sysIcon.Handle,
                            Int32Rect.Empty,
                            BitmapSizeOptions.FromWidthAndHeight(32, 32));
                        src.Freeze();
                        return src;
                    }
                }
            }
            catch
            {
                // Fallback to glyph
            }
            return null;
        }
    }

    public sealed class DropShelfService
    {
        private readonly List<ShelfFileItem> _items = new List<ShelfFileItem>();
        public IReadOnlyList<ShelfFileItem> Items => _items;
        public bool HasItems => _items.Count > 0;

        public event Action? Changed;

        public void AddPaths(IEnumerable<string> paths)
        {
            bool modified = false;
            foreach (string path in paths)
            {
                if (string.IsNullOrWhiteSpace(path)) continue;
                if (!_items.Exists(i => string.Equals(i.FullPath, path, StringComparison.OrdinalIgnoreCase)))
                {
                    _items.Add(new ShelfFileItem(path));
                    modified = true;
                }
            }
            if (modified) Changed?.Invoke();
        }

        public void Remove(ShelfFileItem item)
        {
            if (_items.Remove(item)) Changed?.Invoke();
        }

        public void Clear()
        {
            if (_items.Count == 0) return;
            _items.Clear();
            Changed?.Invoke();
        }
    }
}
