using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using AirIsland.Models;
using AirIsland.Services;

namespace AirIsland.UI
{
    public enum IslandMode { Idle, Compact, Alert, Expanded }
    public enum ExpandedKind { Media, Timer, Stopwatch, Shelf }
    public enum CompactActivity { None, Media, Timer, Stopwatch, Shelf }

    public partial class IslandWindow : Window
    {
        public AppSettings Settings { get; }
        public bool IsRepositionMode { get; private set; }
        public event Action? OpenPositionWindowRequested;

        // Services
        private readonly WindowsMediaMonitor _media = new WindowsMediaMonitor();
        private readonly WindowsAudioMonitor _audio = new WindowsAudioMonitor();
        private readonly WindowsBatteryMonitor _battery = new WindowsBatteryMonitor();
        private readonly LiveTimerService _timer = new LiveTimerService();
        private readonly LiveStopwatchService _stopwatch = new LiveStopwatchService();
        private readonly DropShelfService _shelf = new DropShelfService();

        // State
        private IslandMode _mode = IslandMode.Idle;
        private ExpandedKind _expandedKind = ExpandedKind.Media;
        private bool _isPinnedExpanded;
        private bool _isHovering;
        private bool _isDragTargeted;
        private bool _isScrubbing;
        private bool _isScrubberHovered;
        private bool _isVolumeDragging;
        private bool _showInlineVolume;
        private bool _alertActive;
        private double _scrubFraction;
        private DateTime _lastInteractionUtc = DateTime.MinValue;

        // Reposition drag tracking
        private bool _isDraggingWindowPosition;
        private NativeInterop.POINT _dragLastCursor;

        // Win32 / Pointer tracking
        private IntPtr _hwnd;
        private readonly DispatcherTimer _pointerTimer;
        private readonly DispatcherTimer _liveClockTimer;
        private readonly DispatcherTimer _alertTimer;
        private readonly DispatcherTimer _hoverExpandTimer;
        private readonly DispatcherTimer _hoverCollapseTimer;
        private bool _wasMouseDownOutside;

        // Apple Spring Physics (`dampingRatio = 0.694` expand overshoot!)
        private readonly SpringValue _springW = new SpringValue(156);
        private readonly SpringValue _springH = new SpringValue(34);
        private readonly SpringValue _springR = new SpringValue(17);
        private readonly SpringValue _springElasticX = new SpringValue(0);
        private readonly SpringValue _springElasticScaleX = new SpringValue(1);
        private readonly SpringValue _springElasticScaleY = new SpringValue(1);
        private readonly SpringValue _springScrubH = new SpringValue(5.5);
        private readonly SpringValue _springScrubStretch = new SpringValue(0);
        private readonly SpringEngine _springEngine;

        private const double BaseCanvasWidth = 540;
        private const double BaseCanvasHeight = 270;
        private const double TopMargin = 10;

        public IslandWindow(AppSettings settings)
        {
            InitializeComponent();
            Settings = settings;

            _springEngine = new SpringEngine(StepSprings);

            _pointerTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(32) };
            _pointerTimer.Tick += OnPointerPollTick;

            _liveClockTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(100) };
            _liveClockTimer.Tick += OnLiveClockTick;

            _alertTimer = new DispatcherTimer();
            _alertTimer.Tick += (_, _) => DismissAlert();

            _hoverExpandTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(180) };
            _hoverExpandTimer.Tick += (_, _) =>
            {
                _hoverExpandTimer.Stop();
                if (_isHovering && _mode != IslandMode.Expanded) Expand(null, pin: false);
            };

            _hoverCollapseTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(320) };
            _hoverCollapseTimer.Tick += (_, _) =>
            {
                _hoverCollapseTimer.Stop();
                if (!_isHovering && !_isDragTargeted && !_isScrubbing && !_isVolumeDragging) Collapse(force: false);
            };

            WireServices();

            SourceInitialized += OnSourceInitialized;
            Loaded += OnLoaded;
        }

        private void OnSourceInitialized(object? sender, EventArgs e)
        {
            _hwnd = new WindowInteropHelper(this).Handle;
            NativeInterop.ConfigureFloatingOverlayWindow(_hwnd, clickThrough: true);
            HwndSource.FromHwnd(_hwnd)?.AddHook(WndProc);
        }

        private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            // Never steal focus from foreground apps (Chrome, VS Code, games)
            if (msg == NativeInterop.WM_MOUSEACTIVATE)
            {
                handled = true;
                return new IntPtr(NativeInterop.MA_NOACTIVATE);
            }
            return IntPtr.Zero;
        }

        private async void OnLoaded(object sender, RoutedEventArgs e)
        {
            ApplyPositionAndScaleToWindow();
            RefreshAllVisuals(animate: false);
            _pointerTimer.Start();
            await _media.StartAsync();
        }

        private void WireServices()
        {
            _media.MediaChanged += _ =>
            {
                ReconcileRestingMode();
                RefreshAllVisuals(animate: true);
            };

            _audio.VolumeChanged += (vol, muted) =>
            {
                UpdateVolumeVisuals();
                if (Settings.ShowVolumeHUD && _mode != IslandMode.Expanded)
                {
                    ShowVolumeAlert(vol, muted);
                }
            };

            _audio.OutputDeviceChanged += name =>
            {
                OutputDeviceGlyph.Text = _audio.DeviceGlyph;
                ShowTextAlert(_audio.DeviceGlyph, "Audio", name, Colors.White, 2.6);
            };

            _battery.PowerAlertTriggered += st =>
            {
                if (st.IsPluggedIn)
                {
                    ShowTextAlert("\uE945", "Charging", $"{st.Percentage}%", Color.FromRgb(48, 209, 88), 2.8);
                }
                else if (st.IsLow)
                {
                    ShowTextAlert("\uEBA0", "Low Battery", $"{st.Percentage}%", Color.FromRgb(255, 69, 58), 3.2);
                }
            };

            _timer.StateChanged += () =>
            {
                ReconcileRestingMode();
                RefreshAllVisuals(animate: true);
            };
            _timer.TimerFinished += label =>
            {
                ShowTextAlert("\uE916", label, "0:00", Color.FromRgb(255, 159, 10), 4.5);
            };

            _stopwatch.StateChanged += () =>
            {
                UpdateLiveClockTimerState();
                ReconcileRestingMode();
                RefreshAllVisuals(animate: true);
            };

            _shelf.Changed += () =>
            {
                RebuildShelfItems();
                ReconcileRestingMode();
                RefreshAllVisuals(animate: true);
            };
        }

        // MARK: - Window Positioning & Scale

        public void SetPositionAndScale(double offsetX, double offsetY, double scale)
        {
            Settings.OffsetX = offsetX;
            Settings.OffsetY = Math.Max(0, offsetY);
            Settings.IslandScale = Math.Clamp(scale, 0.75, 1.40);
            Settings.Save();
            ApplyPositionAndScaleToWindow();
        }

        public void ResetPositionAndSize()
        {
            SetRepositionMode(false);
            SetPositionAndScale(0, 0, 1.0);
        }

        public void RecenterAtTop()
        {
            SetPositionAndScale(0, 0, Settings.IslandScale);
        }

        public void SetRepositionMode(bool enabled)
        {
            IsRepositionMode = enabled;
            ShellRimBrush.GradientStops[0].Color = enabled ? Color.FromArgb(220, 48, 209, 255) : Color.FromArgb(16, 255, 255, 255);
            ShellRimBrush.GradientStops[1].Color = enabled ? Color.FromArgb(180, 48, 209, 255) : Color.FromArgb(43, 255, 255, 255);
            IslandShell.BorderThickness = new Thickness(enabled ? 1.5 : 0.7);
            IslandShell.Cursor = enabled ? Cursors.SizeAll : Cursors.Arrow;
        }

        private void ApplyPositionAndScaleToWindow()
        {
            double s = Settings.IslandScale;
            GlobalScaleTransform.ScaleX = s;
            GlobalScaleTransform.ScaleY = s;

            Width = Math.Ceiling(BaseCanvasWidth * s);
            Height = Math.Ceiling(BaseCanvasHeight * s);

            double screenW = SystemParameters.PrimaryScreenWidth;
            double screenH = SystemParameters.PrimaryScreenHeight;
            Left = Math.Round((screenW - Width) / 2.0 + Settings.OffsetX);
            Top = Math.Round(Math.Clamp(Settings.OffsetY, 0, Math.Max(0, screenH - 80)));
        }

        // MARK: - Dynamic Click-Through & Hover Tracking

        private Rect GetPrimaryShellDipRectInScreen()
        {
            double s = Settings.IslandScale;
            double w = _springW.Current * s;
            double h = _springH.Current * s;
            double x = Left + (Width - w) / 2.0;
            double y = Top + TopMargin * s;
            return new Rect(x, y, w, h);
        }

        private Rect? GetMitosisDipRectInScreen()
        {
            if (MitosisPill.Visibility != Visibility.Visible) return null;
            double s = Settings.IslandScale;
            double d = 37.0 * s;
            double offset = MitosisOffsetTransform.X * s;
            double x = Left + Width / 2.0 + offset - d / 2.0;
            double y = Top + TopMargin * s;
            return new Rect(x, y, d, d);
        }

        private Point GetCursorPositionInDip()
        {
            if (!NativeInterop.GetCursorPos(out var pt)) return new Point(-9999, -9999);
            var source = PresentationSource.FromVisual(this);
            if (source?.CompositionTarget != null)
            {
                var m = source.CompositionTarget.TransformFromDevice;
                return m.Transform(new Point(pt.X, pt.Y));
            }
            return new Point(pt.X, pt.Y);
        }

        private void OnPointerPollTick(object? sender, EventArgs e)
        {
            if (_hwnd == IntPtr.Zero) return;

            Point cursor = GetCursorPositionInDip();

            // Fast O(1) reject when pointer is outside the entire overlay bounds
            Rect windowRect = new Rect(Left - 8, Top - 8, Width + 16, Height + 16);
            bool inWindow = windowRect.Contains(cursor);

            bool inside = false;
            if (inWindow)
            {
                Rect primary = GetPrimaryShellDipRectInScreen();
                inside = primary.Contains(cursor);
                if (!inside && GetMitosisDipRectInScreen() is Rect mRect)
                {
                    inside = mRect.Contains(cursor);
                }
            }

            bool shouldCapture = inside || _isDragTargeted || _isScrubbing || _isVolumeDragging || _isDraggingWindowPosition;
            NativeInterop.SetClickThrough(_hwnd, !shouldCapture);

            if (inside != _isHovering)
            {
                SetHovering(inside);
            }

            // Collapse expanded island on clicks outside its bounds
            bool anyClick = NativeInterop.IsLeftMouseDown() || NativeInterop.IsRightMouseDown();
            if (_mode == IslandMode.Expanded && anyClick && !inside && !_isScrubbing && !_isVolumeDragging && !_isDraggingWindowPosition)
            {
                if (!_wasMouseDownOutside)
                {
                    _wasMouseDownOutside = true;
                    Collapse(force: true);
                }
            }
            else if (!anyClick)
            {
                _wasMouseDownOutside = false;
            }
        }

        private void SetHovering(bool hovering)
        {
            _isHovering = hovering;
            UpdateTargetDimensions(animate: true);

            if (hovering)
            {
                _hoverCollapseTimer.Stop();
                if (Settings.HoverToExpand && _mode != IslandMode.Expanded)
                {
                    _hoverExpandTimer.Stop();
                    _hoverExpandTimer.Start();
                }
            }
            else
            {
                _hoverExpandTimer.Stop();
                if (_mode == IslandMode.Expanded && !_isPinnedExpanded && !_isDragTargeted && !_isScrubbing && !_isVolumeDragging)
                {
                    _hoverCollapseTimer.Stop();
                    _hoverCollapseTimer.Start();
                }
            }
        }

        // MARK: - Activity Priority & State Machine

        private CompactActivity PrimaryCompactActivity
        {
            get
            {
                if (_media.Current.IsPlaying) return CompactActivity.Media;
                if (_timer.IsRunning) return CompactActivity.Timer;
                if (_stopwatch.IsRunning) return CompactActivity.Stopwatch;
                if (_timer.IsActive) return CompactActivity.Timer;
                if (_stopwatch.IsActive) return CompactActivity.Stopwatch;
                if (_shelf.HasItems) return CompactActivity.Shelf;
                return CompactActivity.None;
            }
        }

        private CompactActivity? MitosisActivity
        {
            get
            {
                if (_mode != IslandMode.Compact) return null;
                return PrimaryCompactActivity switch
                {
                    CompactActivity.Media => _timer.IsActive ? CompactActivity.Timer
                        : (_stopwatch.IsActive ? CompactActivity.Stopwatch : (_shelf.HasItems ? CompactActivity.Shelf : null)),
                    CompactActivity.Timer => _stopwatch.IsActive ? CompactActivity.Stopwatch : (_shelf.HasItems ? CompactActivity.Shelf : null),
                    CompactActivity.Stopwatch => _timer.IsActive ? CompactActivity.Timer : (_shelf.HasItems ? CompactActivity.Shelf : null),
                    _ => null
                };
            }
        }

        private ExpandedKind PreferredExpandedKind()
        {
            if (_isDragTargeted) return ExpandedKind.Shelf;
            if (!_media.Current.IsEmpty && _media.Current.IsPlaying) return ExpandedKind.Media;
            if (_timer.IsRunning) return ExpandedKind.Timer;
            if (_stopwatch.IsRunning) return ExpandedKind.Stopwatch;
            if (_timer.IsActive) return ExpandedKind.Timer;
            if (_stopwatch.IsActive) return ExpandedKind.Stopwatch;
            return ExpandedKind.Media;
        }

        private void ReconcileRestingMode()
        {
            if (_mode == IslandMode.Expanded || _alertActive) return;
            IslandMode target = PrimaryCompactActivity != CompactActivity.None ? IslandMode.Compact : IslandMode.Idle;
            if (_mode != target)
            {
                _mode = target;
                UpdateTargetDimensions(animate: true);
            }
            UpdateLiveClockTimerState();
        }

        public void ToggleExpanded()
        {
            if (_mode == IslandMode.Expanded) Collapse(force: true);
            else Expand(null, pin: true);
        }

        public void Expand(ExpandedKind? kind, bool pin)
        {
            _hoverExpandTimer.Stop();
            _hoverCollapseTimer.Stop();
            _expandedKind = kind ?? PreferredExpandedKind();
            if (pin) _isPinnedExpanded = true;
            _mode = IslandMode.Expanded;
            UpdateLiveClockTimerState();
            RefreshAllVisuals(animate: true);
        }

        public void Collapse(bool force)
        {
            if (_isScrubbing || _isVolumeDragging) return;
            if (!force && (DateTime.UtcNow - _lastInteractionUtc).TotalSeconds < 0.85) return;
            if (_isPinnedExpanded && !force) return;

            _hoverExpandTimer.Stop();
            _hoverCollapseTimer.Stop();
            _isPinnedExpanded = false;
            _showInlineVolume = false;

            _mode = _alertActive ? IslandMode.Alert : (PrimaryCompactActivity != CompactActivity.None ? IslandMode.Compact : IslandMode.Idle);
            UpdateLiveClockTimerState();
            RefreshAllVisuals(animate: true);
        }

        private void NoteUserInteraction()
        {
            _lastInteractionUtc = DateTime.UtcNow;
            _hoverCollapseTimer.Stop();
        }

        // MARK: - Alerts

        private void ShowTextAlert(string glyph, string leftText, string rightText, Color rightTint, double seconds)
        {
            _alertActive = true;
            AlertLeftGlyph.Text = glyph;
            AlertLeftGlyph.Foreground = new SolidColorBrush(rightTint);
            AlertLeftText.Text = leftText;
            AlertRightText.Text = rightText;
            AlertRightText.Foreground = new SolidColorBrush(rightTint);
            AlertRightText.Visibility = Visibility.Visible;
            AlertVolumeTrack.Visibility = Visibility.Collapsed;

            PresentAlert(seconds);
        }

        private void ShowVolumeAlert(float level, bool muted)
        {
            _alertActive = true;
            string glyph = muted || level <= 0.01f ? "\uE74F" : (level < 0.35f ? "\uE993" : (level < 0.7f ? "\uE994" : "\uE995"));
            Color tint = muted ? Color.FromRgb(255, 69, 58) : Colors.White;

            AlertLeftGlyph.Text = glyph;
            AlertLeftGlyph.Foreground = new SolidColorBrush(tint);
            AlertLeftText.Text = muted ? "Muted" : "Volume";
            AlertRightText.Visibility = Visibility.Collapsed;
            AlertVolumeTrack.Visibility = Visibility.Visible;
            AlertVolumeFill.Background = new SolidColorBrush(tint);
            AlertVolumeFill.Width = Math.Max(5, 74.0 * (muted ? 0 : level));

            PresentAlert(1.65);
        }

        private void PresentAlert(double seconds)
        {
            _alertTimer.Stop();
            _alertTimer.Interval = TimeSpan.FromSeconds(seconds);
            _alertTimer.Start();

            if (_mode != IslandMode.Expanded)
            {
                _mode = IslandMode.Alert;
                RefreshAllVisuals(animate: true);
            }
        }

        private void DismissAlert()
        {
            _alertTimer.Stop();
            _alertActive = false;
            if (_mode == IslandMode.Alert)
            {
                _mode = PrimaryCompactActivity != CompactActivity.None ? IslandMode.Compact : IslandMode.Idle;
                RefreshAllVisuals(animate: true);
            }
        }

        // MARK: - Quick Menu Actions

        public void StartQuickTimer(int minutes, string label)
        {
            _timer.Start(minutes, label);
            Expand(ExpandedKind.Timer, pin: true);
        }

        public void StartStopwatchFromMenu()
        {
            if (!_stopwatch.IsRunning) _stopwatch.StartOrToggle();
            Expand(ExpandedKind.Stopwatch, pin: true);
        }

        public void OpenDropShelf() => Expand(ExpandedKind.Shelf, pin: true);

        public void PreviewChargingAlert() =>
            ShowTextAlert("\uE945", "Charging", $"{_battery.Current.Percentage}%", Color.FromRgb(48, 209, 88), 2.8);

        public void PreviewAudioAlert() =>
            ShowTextAlert(_audio.DeviceGlyph, "Audio", _audio.DeviceName, Colors.White, 2.8);

        // MARK: - Spring Layout & Visual Updates

        private (double w, double h, double r) TargetGeometry()
        {
            double hoverW = (_isHovering && _mode != IslandMode.Expanded) ? 14 : 0;
            double hoverH = (_isHovering && _mode != IslandMode.Expanded) ? 2.5 : 0;

            return _mode switch
            {
                IslandMode.Idle => (156 + hoverW, 34 + hoverH, 17),
                IslandMode.Compact => (PrimaryCompactActivity switch
                {
                    CompactActivity.Stopwatch => 264,
                    CompactActivity.Timer => 246,
                    _ => 238
                } + hoverW, 37 + hoverH, 18.5),
                IslandMode.Alert => (316, 40, 20),
                IslandMode.Expanded => _expandedKind switch
                {
                    ExpandedKind.Media => (414, _showInlineVolume ? 204 : 188, 40),
                    ExpandedKind.Timer => (396, 140, 38),
                    ExpandedKind.Stopwatch => (396, _stopwatch.Laps.Count > 0 ? 172 : 140, 38),
                    ExpandedKind.Shelf => (396, _shelf.HasItems ? 168 : 144, 38),
                    _ => (408, 184, 40)
                },
                _ => (156, 34, 17)
            };
        }

        private void UpdateTargetDimensions(bool animate)
        {
            var (w, h, r) = TargetGeometry();
            if (!animate)
            {
                _springW.Snap(w);
                _springH.Snap(h);
                _springR.Snap(r);
                ApplyShellGeometry();
                return;
            }

            bool expanding = _mode == IslandMode.Expanded || _mode == IslandMode.Alert;
            double resp = expanding ? 0.44 : 0.34;
            double damp = expanding ? 0.694 : 0.80;

            _springW.AnimateTo(w, resp, damp);
            _springH.AnimateTo(h, resp, damp);
            _springR.AnimateTo(r, resp, damp);
            _springEngine.Wake();
        }

        private void TriggerElasticNudge(double dirX = 0, bool squish = false)
        {
            NoteUserInteraction();
            _springElasticX.AnimateTo(0, 0.32, 0.62);
            _springElasticX.Impulse(dirX * 26.0);

            _springElasticScaleX.AnimateTo(1.0, 0.28, 0.65);
            _springElasticScaleY.AnimateTo(1.0, 0.28, 0.65);
            if (squish)
            {
                _springElasticScaleX.Impulse(-0.22);
                _springElasticScaleY.Impulse(-0.28);
            }
            else if (Math.Abs(dirX) > 0.1)
            {
                _springElasticScaleX.Impulse(0.24);
            }
            _springEngine.Wake();
        }

        private void StepSprings(double dt)
        {
            bool active = false;
            active |= _springW.Step(dt);
            active |= _springH.Step(dt);
            active |= _springR.Step(dt);
            active |= _springElasticX.Step(dt);
            active |= _springElasticScaleX.Step(dt);
            active |= _springElasticScaleY.Step(dt);
            active |= _springScrubH.Step(dt);
            active |= _springScrubStretch.Step(dt);

            ApplyShellGeometry();
            ApplyScrubberSpringVisuals();

            if (!active)
            {
                _springEngine.Sleep();
            }
        }

        private void ApplyShellGeometry()
        {
            double w = Math.Max(40, _springW.Current);
            double h = Math.Max(20, _springH.Current);
            double r = Math.Clamp(_springR.Current, 8, Math.Min(w, h) / 2.0);

            IslandShell.Width = w;
            IslandShell.Height = h;
            IslandShell.CornerRadius = new CornerRadius(r);
            AmbientGlowOverlay.CornerRadius = new CornerRadius(r);

            ElasticTranslate.X = _springElasticX.Current;
            ElasticScale.ScaleX = Math.Clamp(_springElasticScaleX.Current, 0.92, 1.08);
            ElasticScale.ScaleY = Math.Clamp(_springElasticScaleY.Current, 0.92, 1.08);

            MitosisOffsetTransform.X = w / 2.0 + 8.0 + 18.5;
        }

        private void ApplyScrubberSpringVisuals()
        {
            double sh = Math.Clamp(_springScrubH.Current, 5.0, 14.0);
            ScrubberTrack.Height = sh;
            ScrubberTrack.CornerRadius = new CornerRadius(sh / 2.0);

            double stretch = _springScrubStretch.Current;
            ScrubberElasticOffset.X = stretch;
            ScrubberElasticScale.ScaleX = 1.0 + Math.Abs(stretch) * 0.012;
        }

        private void RefreshAllVisuals(bool animate)
        {
            UpdateTargetDimensions(animate);

            CompactView.Visibility = _mode == IslandMode.Compact ? Visibility.Visible : Visibility.Collapsed;
            AlertView.Visibility = _mode == IslandMode.Alert ? Visibility.Visible : Visibility.Collapsed;
            ExpandedView.Visibility = _mode == IslandMode.Expanded ? Visibility.Visible : Visibility.Collapsed;

            ShellShadow.BlurRadius = _mode == IslandMode.Expanded ? 28 : (_mode == IslandMode.Idle ? 0 : 12);
            ShellShadow.ShadowDepth = _mode == IslandMode.Expanded ? 10 : (_mode == IslandMode.Idle ? 0 : 3);
            ShellShadow.Opacity = _mode == IslandMode.Expanded ? 0.50 : (_mode == IslandMode.Idle ? 0.0 : 0.28);

            // Mitosis detached pill
            var mitosis = MitosisActivity;
            if (mitosis.HasValue)
            {
                MitosisPill.Visibility = Visibility.Visible;
                (MitosisGlyph.Text, MitosisGlyph.Foreground) = mitosis.Value switch
                {
                    CompactActivity.Timer => ("\uE916", new SolidColorBrush(Color.FromRgb(255, 159, 10))),
                    CompactActivity.Stopwatch => ("\uED5A", new SolidColorBrush(Color.FromRgb(255, 159, 10))),
                    _ => ("\uE8B7", new SolidColorBrush(Color.FromArgb(230, 255, 255, 255)))
                };
            }
            else
            {
                MitosisPill.Visibility = Visibility.Collapsed;
            }

            UpdateCompactVisuals();
            UpdateExpandedVisuals();
        }

        private void UpdateCompactVisuals()
        {
            if (_mode != IslandMode.Compact)
            {
                CompactWaveform.Configure(false, _media.Current.AccentColor, 14);
                return;
            }

            var act = PrimaryCompactActivity;
            var orange = new SolidColorBrush(Color.FromRgb(255, 159, 10));

            switch (act)
            {
                case CompactActivity.Media:
                    CompactArtBorder.Visibility = Visibility.Visible;
                    CompactLeftGlyph.Visibility = Visibility.Collapsed;
                    CompactArtBorder.Width = _media.Current.IsVideo ? 30 : 22;
                    CompactArtBorder.Height = _media.Current.IsVideo ? 19 : 22;
                    CompactArtImage.Source = _media.Current.Artwork;

                    CompactWaveform.Visibility = Visibility.Visible;
                    CompactRightText.Visibility = Visibility.Collapsed;
                    CompactWaveform.Configure(_media.Current.IsPlaying, _media.Current.AccentColor, 14);
                    break;

                case CompactActivity.Timer:
                    CompactArtBorder.Visibility = Visibility.Collapsed;
                    CompactLeftGlyph.Visibility = Visibility.Visible;
                    CompactLeftGlyph.Text = "\uE916";
                    CompactLeftGlyph.Foreground = orange;

                    CompactWaveform.Visibility = Visibility.Collapsed;
                    CompactWaveform.Configure(false, _media.Current.AccentColor, 14);
                    CompactRightText.Visibility = Visibility.Visible;
                    CompactRightText.Foreground = orange;
                    CompactRightText.Text = _timer.FormattedRemaining;
                    break;

                case CompactActivity.Stopwatch:
                    CompactArtBorder.Visibility = Visibility.Collapsed;
                    CompactLeftGlyph.Visibility = Visibility.Visible;
                    CompactLeftGlyph.Text = "\uED5A";
                    CompactLeftGlyph.Foreground = orange;

                    CompactWaveform.Visibility = Visibility.Collapsed;
                    CompactWaveform.Configure(false, _media.Current.AccentColor, 14);
                    CompactRightText.Visibility = Visibility.Visible;
                    CompactRightText.Foreground = orange;
                    CompactRightText.Text = LiveStopwatchService.FormatCompact(_stopwatch.TotalElapsedSeconds);
                    break;

                case CompactActivity.Shelf:
                    CompactArtBorder.Visibility = Visibility.Collapsed;
                    CompactLeftGlyph.Visibility = Visibility.Visible;
                    CompactLeftGlyph.Text = "\uE8B7";
                    CompactLeftGlyph.Foreground = Brushes.White;

                    CompactWaveform.Visibility = Visibility.Collapsed;
                    CompactWaveform.Configure(false, _media.Current.AccentColor, 14);
                    CompactRightText.Visibility = Visibility.Visible;
                    CompactRightText.Foreground = Brushes.White;
                    CompactRightText.Text = _shelf.Items.Count.ToString();
                    break;
            }
        }

        private void UpdateExpandedVisuals()
        {
            if (_mode != IslandMode.Expanded)
            {
                ExpandedWaveform.Configure(false, _media.Current.AccentColor, 18);
                AmbientGlowOverlay.Opacity = 0;
                return;
            }

            bool showHeader = _timer.IsActive || _stopwatch.IsActive || _shelf.HasItems || _expandedKind != ExpandedKind.Media;
            ExpandedHeaderStrip.Visibility = showHeader ? Visibility.Visible : Visibility.Collapsed;
            HeaderTimerBtn.Visibility = _timer.IsActive ? Visibility.Visible : Visibility.Collapsed;
            HeaderStopwatchBtn.Visibility = _stopwatch.IsActive ? Visibility.Visible : Visibility.Collapsed;
            HeaderShelfBtn.Visibility = (_shelf.HasItems || _expandedKind == ExpandedKind.Shelf) ? Visibility.Visible : Visibility.Collapsed;

            ExpandedMediaPanel.Visibility = _expandedKind == ExpandedKind.Media ? Visibility.Visible : Visibility.Collapsed;
            ExpandedTimerPanel.Visibility = _expandedKind == ExpandedKind.Timer ? Visibility.Visible : Visibility.Collapsed;
            ExpandedStopwatchPanel.Visibility = _expandedKind == ExpandedKind.Stopwatch ? Visibility.Visible : Visibility.Collapsed;
            ExpandedShelfPanel.Visibility = _expandedKind == ExpandedKind.Shelf ? Visibility.Visible : Visibility.Collapsed;

            // Ambient artwork glow
            if (_expandedKind == ExpandedKind.Media && !_media.Current.IsEmpty)
            {
                Color c = _media.Current.AccentColor;
                AmbientGlowStop.Color = Color.FromArgb(44, c.R, c.G, c.B);
                AmbientGlowOverlay.Opacity = 1.0;
            }
            else
            {
                AmbientGlowOverlay.Opacity = 0.0;
            }

            // Media card
            var track = _media.Current;
            ExpandedArtBorder.Width = track.IsVideo ? 80 : 56;
            ExpandedArtBorder.Height = track.IsVideo ? 48 : 56;
            ExpandedArtBorder.CornerRadius = new CornerRadius(track.IsVideo ? 12 : 14);
            ExpandedArtImage.Source = track.Artwork;
            ExpandedArtFallback.Visibility = track.Artwork == null ? Visibility.Visible : Visibility.Collapsed;

            ExpandedTitleText.Text = track.IsEmpty ? _audio.DeviceName : track.Title;
            ExpandedArtistText.Text = track.IsEmpty ? "Not Playing" : track.Artist;
            PlayPauseGlyph.Text = track.IsPlaying ? "\uE769" : "\uE768";
            OutputDeviceGlyph.Text = _audio.DeviceGlyph;
            ExpandedWaveform.Configure(_expandedKind == ExpandedKind.Media && track.IsPlaying, track.AccentColor, 18);

            ScrubberRow.Visibility = !_showInlineVolume ? Visibility.Visible : Visibility.Collapsed;
            VolumeSliderRow.Visibility = _showInlineVolume ? Visibility.Visible : Visibility.Collapsed;
            UpdateScrubberVisuals();
            UpdateVolumeVisuals();

            // Timer card
            TimerLabelText.Text = _timer.Label;
            TimerBigCountdown.Text = _timer.FormattedRemaining;
            TimerPauseGlyph.Text = _timer.IsRunning ? "\uE769" : "\uE768";

            // Stopwatch card
            UpdateStopwatchVisuals();
        }

        private void UpdateLiveClockTimerState()
        {
            bool needsFastTick =
                (_stopwatch.IsRunning && (_mode == IslandMode.Compact || (_mode == IslandMode.Expanded && _expandedKind == ExpandedKind.Stopwatch))) ||
                (_mode == IslandMode.Expanded && _expandedKind == ExpandedKind.Media && _media.Current.IsPlaying && _media.Current.Duration.TotalSeconds > 0);

            if (needsFastTick)
            {
                _liveClockTimer.Interval = _stopwatch.IsRunning ? TimeSpan.FromMilliseconds(50) : TimeSpan.FromMilliseconds(500);
                if (!_liveClockTimer.IsEnabled) _liveClockTimer.Start();
            }
            else
            {
                _liveClockTimer.Stop();
            }
        }

        private void OnLiveClockTick(object? sender, EventArgs e)
        {
            if (_mode == IslandMode.Compact && PrimaryCompactActivity == CompactActivity.Stopwatch)
            {
                CompactRightText.Text = LiveStopwatchService.FormatCompact(_stopwatch.TotalElapsedSeconds);
            }
            else if (_mode == IslandMode.Expanded && _expandedKind == ExpandedKind.Stopwatch)
            {
                UpdateStopwatchVisuals();
            }
            else if (_mode == IslandMode.Expanded && _expandedKind == ExpandedKind.Media && !_isScrubbing)
            {
                UpdateScrubberVisuals();
            }
        }

        private void UpdateStopwatchVisuals()
        {
            StopwatchToggleGlyph.Text = _stopwatch.IsRunning ? "\uE769" : "\uE768";
            StopwatchLapResetGlyph.Text = _stopwatch.IsRunning ? "\uE7C1" : "\uE72C";
            StopwatchHeaderLabel.Text = _stopwatch.Laps.Count > 0 ? $"Lap {_stopwatch.CurrentLapNumber}" : "Stopwatch";
            StopwatchBigDisplay.Text = LiveStopwatchService.FormatDetailed(_stopwatch.TotalElapsedSeconds);
            StopwatchBigDisplay.Foreground = new SolidColorBrush(_stopwatch.IsRunning ? Colors.White : Color.FromArgb(175, 255, 255, 255));

            if (_stopwatch.Laps.Count > 0)
            {
                StopwatchLapStrip.Visibility = Visibility.Visible;
                StopwatchCurrentLapText.Text = $"Lap {_stopwatch.CurrentLapNumber}  {LiveStopwatchService.FormatDetailed(_stopwatch.CurrentLapSeconds)}";
                StopwatchLastLapText.Text = $"Last  {LiveStopwatchService.FormatDetailed(_stopwatch.Laps[^1])}";
            }
            else
            {
                StopwatchLapStrip.Visibility = Visibility.Collapsed;
            }
        }

        // MARK: - Apple Hold-and-Drag Expanding Media Scrubber

        private void UpdateScrubberVisuals()
        {
            double dur = Math.Max(0, _media.Current.Duration.TotalSeconds);
            double elapsed = _isScrubbing
                ? _scrubFraction * dur
                : _media.Current.CurrentElapsedSeconds(DateTime.UtcNow);
            double remaining = Math.Max(0, dur - elapsed);
            double pct = dur > 0 ? Math.Clamp(elapsed / dur, 0, 1) : 0;

            ScrubElapsedText.Text = FormatMediaTime(elapsed);
            ScrubRemainingText.Text = dur > 0 ? $"-{FormatMediaTime(remaining)}" : "--:--";

            ScrubElapsedText.FontSize = _isScrubbing ? 11.2 : 10.5;
            ScrubRemainingText.FontSize = _isScrubbing ? 11.2 : 10.5;
            ScrubElapsedText.FontWeight = _isScrubbing ? FontWeights.Bold : FontWeights.Medium;
            ScrubRemainingText.FontWeight = _isScrubbing ? FontWeights.Bold : FontWeights.Medium;
            var tsBrush = new SolidColorBrush(_isScrubbing ? Color.FromArgb(245, 255, 255, 255) : Color.FromArgb(118, 255, 255, 255));
            ScrubElapsedText.Foreground = tsBrush;
            ScrubRemainingText.Foreground = tsBrush;

            ScrubberTrack.Background = new SolidColorBrush(_isScrubbing
                ? Color.FromArgb(72, 255, 255, 255)
                : (_isScrubberHovered ? Color.FromArgb(56, 255, 255, 255) : Color.FromArgb(46, 255, 255, 255)));

            Color fillColor = _media.Current.IsVideo
                ? (_isScrubbing ? Color.FromRgb(255, 59, 48) : Color.FromRgb(255, 69, 58))
                : (_isScrubbing ? Colors.White : Color.FromArgb(_isScrubberHovered ? (byte)242 : (byte)222, 255, 255, 255));
            ScrubberFill.Background = new SolidColorBrush(fillColor);

            double trackW = ScrubberHitZone.ActualWidth;
            if (trackW > 1)
            {
                ScrubberFill.Width = pct > 0 ? Math.Min(trackW, Math.Max(4, trackW * pct)) : 0;
            }
        }

        private void ScrubberHitZone_SizeChanged(object sender, SizeChangedEventArgs e)
        {
            UpdateScrubberVisuals();
        }

        private void Scrubber_MouseEnter(object sender, MouseEventArgs e)
        {
            _isScrubberHovered = true;
            if (!_isScrubbing)
            {
                _springScrubH.AnimateTo(7.0, 0.22, 0.78);
                _springEngine.Wake();
                UpdateScrubberVisuals();
            }
        }

        private void Scrubber_MouseLeave(object sender, MouseEventArgs e)
        {
            _isScrubberHovered = false;
            if (!_isScrubbing)
            {
                _springScrubH.AnimateTo(5.5, 0.22, 0.78);
                _springEngine.Wake();
                UpdateScrubberVisuals();
            }
        }

        private void Scrubber_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            if (_media.Current.Duration.TotalSeconds <= 0) return;
            e.Handled = true;
            NoteUserInteraction();

            _isScrubbing = true;
            ScrubberHitZone.CaptureMouse();
            UpdateScrubFromPoint(e.GetPosition(ScrubberHitZone));

            _springScrubH.AnimateTo(12.0, 0.22, 0.70);
            _springEngine.Wake();
            UpdateScrubberVisuals();
        }

        private void Scrubber_MouseMove(object sender, MouseEventArgs e)
        {
            if (!_isScrubbing) return;
            e.Handled = true;
            NoteUserInteraction();
            UpdateScrubFromPoint(e.GetPosition(ScrubberHitZone));
            UpdateScrubberVisuals();
        }

        private void Scrubber_MouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            if (!_isScrubbing) return;
            e.Handled = true;
            UpdateScrubFromPoint(e.GetPosition(ScrubberHitZone));
            FinishScrub(commitSeek: true);
        }

        private void Scrubber_LostMouseCapture(object sender, MouseEventArgs e)
        {
            if (_isScrubbing) FinishScrub(commitSeek: false);
        }

        private void UpdateScrubFromPoint(Point pt)
        {
            double w = Math.Max(1.0, ScrubberHitZone.ActualWidth);
            double raw = pt.X / w;
            _scrubFraction = Math.Clamp(raw, 0.0, 1.0);

            if (raw < 0)
            {
                _springScrubStretch.Snap(Math.Max(-4.5, raw * 18.0));
            }
            else if (raw > 1)
            {
                _springScrubStretch.Snap(Math.Min(4.5, (raw - 1.0) * 18.0));
            }
            else
            {
                _springScrubStretch.Snap(0);
            }
            ApplyScrubberSpringVisuals();
        }

        private void FinishScrub(bool commitSeek)
        {
            _isScrubbing = false;
            if (ScrubberHitZone.IsMouseCaptured) ScrubberHitZone.ReleaseMouseCapture();

            if (commitSeek && _media.Current.Duration.TotalSeconds > 0)
            {
                double target = _scrubFraction * _media.Current.Duration.TotalSeconds;
                _ = _media.SeekAsync(target);
            }

            _springScrubH.AnimateTo(_isScrubberHovered ? 7.0 : 5.5, 0.28, 0.74);
            _springScrubStretch.AnimateTo(0, 0.28, 0.68);
            _springEngine.Wake();
            UpdateScrubberVisuals();
        }

        // MARK: - Inline Volume Capsule Slider

        private void UpdateVolumeVisuals()
        {
            double trackW = VolumeCapsuleTrack.ActualWidth > 1 ? VolumeCapsuleTrack.ActualWidth : 360;
            double v = _audio.IsMuted ? 0 : Math.Clamp(_audio.Volume, 0, 1);
            VolumeCapsuleFill.Width = Math.Max(22, trackW * v);
            VolumeCapsuleGlyph.Text = (_audio.IsMuted || v <= 0.01) ? "\uE74F" : (v < 0.35 ? "\uE993" : (v < 0.7 ? "\uE994" : "\uE995"));
            VolumeCapsuleGlyph.Foreground = new SolidColorBrush(v > 0.12 ? Color.FromArgb(215, 0, 0, 0) : Color.FromArgb(225, 255, 255, 255));
        }

        private void VolumeSlider_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            e.Handled = true;
            NoteUserInteraction();
            _isVolumeDragging = true;
            VolumeSliderRow.CaptureMouse();
            ApplyVolumeFromPoint(e.GetPosition(VolumeCapsuleTrack));
        }

        private void VolumeSlider_MouseMove(object sender, MouseEventArgs e)
        {
            if (!_isVolumeDragging) return;
            e.Handled = true;
            ApplyVolumeFromPoint(e.GetPosition(VolumeCapsuleTrack));
        }

        private void VolumeSlider_MouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            if (!_isVolumeDragging) return;
            e.Handled = true;
            _isVolumeDragging = false;
            if (VolumeSliderRow.IsMouseCaptured) VolumeSliderRow.ReleaseMouseCapture();
        }

        private void ApplyVolumeFromPoint(Point pt)
        {
            double w = Math.Max(1.0, VolumeCapsuleTrack.ActualWidth);
            float level = (float)Math.Clamp(pt.X / w, 0.0, 1.0);
            _audio.SetVolume(level);
            UpdateVolumeVisuals();
        }

        // MARK: - Drag-and-Drop File Shelf (Strictly Real FileDrop Drags Only!)

        private void Island_DragEnter(object sender, DragEventArgs e)
        {
            if (e.Data.GetDataPresent(DataFormats.FileDrop))
            {
                e.Effects = DragDropEffects.Copy;
                e.Handled = true;
                _isDragTargeted = true;
                Expand(ExpandedKind.Shelf, pin: false);
            }
            else
            {
                e.Effects = DragDropEffects.None;
            }
        }

        private void Island_DragOver(object sender, DragEventArgs e)
        {
            e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        }

        private void Island_DragLeave(object sender, DragEventArgs e)
        {
            _isDragTargeted = false;
            if (!_isHovering && !_isPinnedExpanded)
            {
                _hoverCollapseTimer.Stop();
                _hoverCollapseTimer.Start();
            }
        }

        private void Island_Drop(object sender, DragEventArgs e)
        {
            _isDragTargeted = false;
            if (e.Data.GetDataPresent(DataFormats.FileDrop) && e.Data.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0)
            {
                _shelf.AddPaths(files);
                Expand(ExpandedKind.Shelf, pin: true);
            }
            e.Handled = true;
        }

        private void RebuildShelfItems()
        {
            ShelfItemsHost.Children.Clear();
            bool hasItems = _shelf.HasItems;
            ShelfEmptyHint.Visibility = hasItems ? Visibility.Collapsed : Visibility.Visible;
            ShelfItemsScroll.Visibility = hasItems ? Visibility.Visible : Visibility.Collapsed;
            ShelfFooter.Visibility = hasItems ? Visibility.Visible : Visibility.Collapsed;
            ShelfCountLabel.Text = $"{_shelf.Items.Count} {(_shelf.Items.Count == 1 ? "item" : "items")}";

            foreach (var item in _shelf.Items)
            {
                var card = new Border
                {
                    Width = 68,
                    Height = 68,
                    CornerRadius = new CornerRadius(12),
                    Background = new SolidColorBrush(Color.FromArgb(24, 255, 255, 255)),
                    Margin = new Thickness(0, 0, 8, 0),
                    Padding = new Thickness(6),
                    Cursor = Cursors.Hand,
                    ToolTip = item.FullPath
                };

                var sp = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
                if (item.Icon != null)
                {
                    sp.Children.Add(new Image { Source = item.Icon, Width = 28, Height = 28, Margin = new Thickness(0, 0, 0, 4) });
                }
                else
                {
                    sp.Children.Add(new TextBlock
                    {
                        Text = Directory.Exists(item.FullPath) ? "\uE8B7" : "\uE8A5",
                        FontFamily = new FontFamily("Segoe MDL2 Assets"),
                        FontSize = 22,
                        Foreground = Brushes.White,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(0, 0, 0, 4)
                    });
                }

                sp.Children.Add(new TextBlock
                {
                    Text = item.Name,
                    FontSize = 10,
                    Foreground = new SolidColorBrush(Color.FromArgb(225, 255, 255, 255)),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    MaxWidth = 56,
                    HorizontalAlignment = HorizontalAlignment.Center
                });

                card.Child = sp;
                card.MouseLeftButtonUp += (_, ev) =>
                {
                    ev.Handled = true;
                    NativeInterop.RevealInExplorer(item.FullPath);
                };
                card.MouseMove += (_, ev) =>
                {
                    if (ev.LeftButton == MouseButtonState.Pressed)
                    {
                        var data = new DataObject(DataFormats.FileDrop, new[] { item.FullPath });
                        DragDrop.DoDragDrop(card, data, DragDropEffects.Copy);
                    }
                };
                ShelfItemsHost.Children.Add(card);
            }
        }

        // MARK: - Shell Mouse Interactions & Context Menu

        private void IslandShell_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            if (IsRepositionMode)
            {
                _isDraggingWindowPosition = true;
                NativeInterop.GetCursorPos(out _dragLastCursor);
                IslandShell.CaptureMouse();
                e.Handled = true;
                return;
            }

            if (_mode != IslandMode.Expanded)
            {
                Expand(null, pin: true);
                e.Handled = true;
            }
        }

        private void IslandShell_MouseMove(object sender, MouseEventArgs e)
        {
            if (!_isDraggingWindowPosition) return;
            if (!NativeInterop.GetCursorPos(out var cur)) return;

            var source = PresentationSource.FromVisual(this);
            double scaleX = source?.CompositionTarget?.TransformFromDevice.M11 ?? 1.0;
            double scaleY = source?.CompositionTarget?.TransformFromDevice.M22 ?? 1.0;

            double dx = (cur.X - _dragLastCursor.X) * scaleX;
            double dy = (cur.Y - _dragLastCursor.Y) * scaleY;
            _dragLastCursor = cur;

            SetPositionAndScale(Settings.OffsetX + dx, Math.Max(0, Settings.OffsetY + dy), Settings.IslandScale);
        }

        private void IslandShell_MouseLeftButtonUp(object sender, MouseButtonEventArgs e)
        {
            if (_isDraggingWindowPosition)
            {
                _isDraggingWindowPosition = false;
                if (IslandShell.IsMouseCaptured) IslandShell.ReleaseMouseCapture();
                e.Handled = true;
            }
        }

        private void IslandShell_MouseRightButtonUp(object sender, MouseButtonEventArgs e)
        {
            e.Handled = true;
            var cm = new ContextMenu();

            var toggleItem = new MenuItem { Header = _mode == IslandMode.Expanded ? "Collapse" : "Expand" };
            toggleItem.Click += (_, _) => ToggleExpanded();
            cm.Items.Add(toggleItem);

            cm.Items.Add(new Separator());

            var posItem = new MenuItem { Header = "Position & Size..." };
            posItem.Click += (_, _) => OpenPositionWindowRequested?.Invoke();
            cm.Items.Add(posItem);

            var resetItem = new MenuItem { Header = "Reset to Default" };
            resetItem.Click += (_, _) => ResetPositionAndSize();
            cm.Items.Add(resetItem);

            var hoverItem = new MenuItem { Header = "Hover to Open Island", IsCheckable = true, IsChecked = Settings.HoverToExpand };
            hoverItem.Click += (_, _) =>
            {
                Settings.HoverToExpand = hoverItem.IsChecked;
                Settings.Save();
            };
            cm.Items.Add(hoverItem);

            cm.Items.Add(new Separator());

            var quitItem = new MenuItem { Header = "Quit AirIsland" };
            quitItem.Click += (_, _) => Application.Current.Shutdown();
            cm.Items.Add(quitItem);

            cm.IsOpen = true;
        }

        private void MitosisPill_Click(object sender, MouseButtonEventArgs e)
        {
            e.Handled = true;
            var m = MitosisActivity;
            if (m == CompactActivity.Timer) Expand(ExpandedKind.Timer, pin: true);
            else if (m == CompactActivity.Stopwatch) Expand(ExpandedKind.Stopwatch, pin: true);
            else Expand(ExpandedKind.Shelf, pin: true);
        }

        // MARK: - Button Handlers

        private void HeaderMediaBtn_Click(object sender, RoutedEventArgs e) { NoteUserInteraction(); _expandedKind = ExpandedKind.Media; RefreshAllVisuals(true); }
        private void HeaderTimerBtn_Click(object sender, RoutedEventArgs e) { NoteUserInteraction(); _expandedKind = ExpandedKind.Timer; RefreshAllVisuals(true); }
        private void HeaderStopwatchBtn_Click(object sender, RoutedEventArgs e) { NoteUserInteraction(); _expandedKind = ExpandedKind.Stopwatch; UpdateLiveClockTimerState(); RefreshAllVisuals(true); }
        private void HeaderShelfBtn_Click(object sender, RoutedEventArgs e) { NoteUserInteraction(); _expandedKind = ExpandedKind.Shelf; RefreshAllVisuals(true); }

        private void PrevBtn_Click(object sender, RoutedEventArgs e)
        {
            TriggerElasticNudge(dirX: -5);
            _ = _media.PreviousTrackAsync();
        }

        private void PlayPauseBtn_Click(object sender, RoutedEventArgs e)
        {
            TriggerElasticNudge(squish: true);
            _ = _media.TogglePlayPauseAsync();
        }

        private void NextBtn_Click(object sender, RoutedEventArgs e)
        {
            TriggerElasticNudge(dirX: 5);
            _ = _media.NextTrackAsync();
        }

        private void InlineVolumeBtn_Click(object sender, RoutedEventArgs e)
        {
            NoteUserInteraction();
            _showInlineVolume = !_showInlineVolume;
            RefreshAllVisuals(true);
        }

        private void TimerPauseBtn_Click(object sender, RoutedEventArgs e) { TriggerElasticNudge(squish: true); _timer.TogglePause(); }
        private void TimerAddMinBtn_Click(object sender, RoutedEventArgs e) { NoteUserInteraction(); _timer.AddMinute(); }
        private void OpenClockBtn_Click(object sender, RoutedEventArgs e) { NoteUserInteraction(); NativeInterop.OpenWindowsClock(); }
        private void TimerStopBtn_Click(object sender, RoutedEventArgs e) { NoteUserInteraction(); _timer.Stop(); _expandedKind = ExpandedKind.Media; RefreshAllVisuals(true); }

        private void StopwatchToggleBtn_Click(object sender, RoutedEventArgs e) { TriggerElasticNudge(squish: true); _stopwatch.StartOrToggle(); }
        private void StopwatchLapResetBtn_Click(object sender, RoutedEventArgs e)
        {
            NoteUserInteraction();
            if (_stopwatch.IsRunning) _stopwatch.Lap();
            else _stopwatch.Reset();
        }

        private void ShelfClearBtn_Click(object sender, RoutedEventArgs e) { NoteUserInteraction(); _shelf.Clear(); }

        private static string FormatMediaTime(double seconds)
        {
            int total = Math.Max(0, (int)Math.Floor(seconds));
            int h = total / 3600;
            int m = (total % 3600) / 60;
            int s = total % 60;
            return h > 0 ? $"{h}:{m:D2}:{s:D2}" : $"{m}:{s:D2}";
        }

        public void DisposeResources()
        {
            _pointerTimer.Stop();
            _liveClockTimer.Stop();
            _alertTimer.Stop();
            _hoverExpandTimer.Stop();
            _hoverCollapseTimer.Stop();
            _springEngine.Dispose();
            _media.Dispose();
            _audio.Dispose();
            _battery.Dispose();
            _timer.Dispose();
        }
    }
}
