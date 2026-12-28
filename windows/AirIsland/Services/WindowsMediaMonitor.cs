using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Windows.Media.Control;
using Windows.Storage.Streams;

namespace AirIsland.Services
{
    public sealed class MediaSnapshot
    {
        public string Title { get; init; } = string.Empty;
        public string Artist { get; init; } = string.Empty;
        public string Album { get; init; } = string.Empty;
        public string AppName { get; init; } = string.Empty;
        public string SourceAppId { get; init; } = string.Empty;
        public bool IsVideo { get; init; }
        public bool IsPlaying { get; init; }
        public TimeSpan Duration { get; init; }
        public TimeSpan Position { get; init; }
        public DateTime PositionTimestampUtc { get; init; } = DateTime.UtcNow;
        public BitmapSource? Artwork { get; init; }
        public Color AccentColor { get; init; } = ColorExtractor.DefaultAccent;

        public bool IsEmpty => string.IsNullOrWhiteSpace(Title) && string.IsNullOrWhiteSpace(Artist);

        public double CurrentElapsedSeconds(DateTime utcNow)
        {
            double dur = Math.Max(0, Duration.TotalSeconds);
            double pos = Math.Max(0, Position.TotalSeconds);
            if (!IsPlaying) return dur > 0 ? Math.Min(dur, pos) : pos;
            double live = pos + Math.Max(0, (utcNow - PositionTimestampUtc).TotalSeconds);
            return dur > 0 ? Math.Min(dur, live) : live;
        }
    }

    /// <summary>
    /// Connects to Windows 10/11 Global System Media Transport Controls (SMTC)
    /// to automatically monitor Spotify, Apple Music, YouTube in Chrome/Edge/Firefox/Brave/Arc,
    /// VLC, and any media player with album art, timeline sync, and native seeking.
    /// </summary>
    public sealed class WindowsMediaMonitor : IDisposable
    {
        private GlobalSystemMediaTransportControlsSessionManager? _manager;
        private GlobalSystemMediaTransportControlsSession? _currentSession;
        private string _lastArtKey = string.Empty;
        private BitmapSource? _cachedArt;
        private Color _cachedAccent = ColorExtractor.DefaultAccent;
        private bool _disposed;

        public MediaSnapshot Current { get; private set; } = new MediaSnapshot();
        public event Action<MediaSnapshot>? MediaChanged;

        public async Task StartAsync()
        {
            try
            {
                _manager = await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
                if (_disposed || _manager == null) return;

                _manager.CurrentSessionChanged += OnCurrentSessionChanged;
                _manager.SessionsChanged += OnSessionsChanged;

                AttachBestSession();
                await RefreshAsync();
            }
            catch
            {
                // Gracefully degrade if SMTC is unavailable
            }
        }

        private void OnCurrentSessionChanged(GlobalSystemMediaTransportControlsSessionManager sender, CurrentSessionChangedEventArgs args)
        {
            AttachBestSession();
            _ = RefreshAsync();
        }

        private void OnSessionsChanged(GlobalSystemMediaTransportControlsSessionManager sender, SessionsChangedEventArgs args)
        {
            AttachBestSession();
            _ = RefreshAsync();
        }

        private void AttachBestSession()
        {
            if (_manager == null || _disposed) return;

            var chosen = _manager.GetCurrentSession();
            try
            {
                var sessions = _manager.GetSessions();
                if (chosen == null || chosen.GetPlaybackInfo()?.PlaybackStatus != GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing)
                {
                    foreach (var s in sessions)
                    {
                        if (s.GetPlaybackInfo()?.PlaybackStatus == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing)
                        {
                            chosen = s;
                            break;
                        }
                    }
                    chosen ??= sessions.Count > 0 ? sessions[0] : null;
                }
            }
            catch
            {
                // Keep primary session
            }

            if (ReferenceEquals(chosen, _currentSession)) return;

            DetachCurrentSession();
            _currentSession = chosen;
            if (_currentSession != null)
            {
                _currentSession.MediaPropertiesChanged += OnSessionUpdated;
                _currentSession.PlaybackInfoChanged += OnSessionUpdated;
                _currentSession.TimelinePropertiesChanged += OnSessionUpdated;
            }
        }

        private void DetachCurrentSession()
        {
            if (_currentSession == null) return;
            try
            {
                _currentSession.MediaPropertiesChanged -= OnSessionUpdated;
                _currentSession.PlaybackInfoChanged -= OnSessionUpdated;
                _currentSession.TimelinePropertiesChanged -= OnSessionUpdated;
            }
            catch
            {
                // Session already closed
            }
            _currentSession = null;
        }

        private void OnSessionUpdated(GlobalSystemMediaTransportControlsSession sender, object args)
        {
            _ = RefreshAsync();
        }

        public async Task RefreshAsync()
        {
            if (_disposed) return;
            var session = _currentSession;
            if (session == null)
            {
                Publish(new MediaSnapshot());
                return;
            }

            try
            {
                var props = await session.TryGetMediaPropertiesAsync();
                var playback = session.GetPlaybackInfo();
                var timeline = session.GetTimelineProperties();

                string title = props?.Title?.Trim() ?? string.Empty;
                string artist = props?.Artist?.Trim() ?? string.Empty;
                string album = props?.AlbumTitle?.Trim() ?? string.Empty;
                string sourceId = session.SourceAppUserModelId ?? string.Empty;
                string appName = FriendlyAppName(sourceId);
                bool isVideo = IsLikelyVideoSource(sourceId, title, props?.PlaybackType);
                bool isPlaying = playback?.PlaybackStatus == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing;

                TimeSpan duration = TimeSpan.Zero;
                TimeSpan position = TimeSpan.Zero;
                DateTime anchorUtc = DateTime.UtcNow;

                if (timeline != null)
                {
                    if (timeline.EndTime > timeline.StartTime)
                    {
                        duration = timeline.EndTime - timeline.StartTime;
                        position = timeline.Position - timeline.StartTime;
                        if (position < TimeSpan.Zero) position = TimeSpan.Zero;
                        if (position > duration) position = duration;
                    }
                    if (timeline.LastUpdatedTime != default)
                    {
                        anchorUtc = timeline.LastUpdatedTime.UtcDateTime;
                    }
                }

                string artKey = $"{sourceId}|{artist}|{title}|{album}";
                BitmapSource? art = _cachedArt;
                Color accent = _cachedAccent;

                if (artKey != _lastArtKey)
                {
                    _lastArtKey = artKey;
                    art = await DecodeThumbnailAsync(props?.Thumbnail);
                    accent = art != null ? ColorExtractor.ExtractDominantAccent(art) : ColorExtractor.DefaultAccent;
                    _cachedArt = art;
                    _cachedAccent = accent;
                }

                var snap = new MediaSnapshot
                {
                    Title = title,
                    Artist = string.IsNullOrWhiteSpace(artist) ? appName : artist,
                    Album = album,
                    AppName = appName,
                    SourceAppId = sourceId,
                    IsVideo = isVideo,
                    IsPlaying = isPlaying,
                    Duration = duration,
                    Position = position,
                    PositionTimestampUtc = anchorUtc,
                    Artwork = art,
                    AccentColor = accent
                };

                Publish(snap);
            }
            catch
            {
                // Ignore transient COM/WinRT media transitions
            }
        }

        private void Publish(MediaSnapshot snap)
        {
            Current = snap;
            Application.Current?.Dispatcher.BeginInvoke(() => MediaChanged?.Invoke(snap));
        }

        private static async Task<BitmapSource?> DecodeThumbnailAsync(IRandomAccessStreamReference? thumbRef)
        {
            if (thumbRef == null) return null;
            try
            {
                using IRandomAccessStreamWithContentType stream = await thumbRef.OpenReadAsync();
                using var managedStream = stream.AsStreamForRead();
                using var ms = new MemoryStream();
                await managedStream.CopyToAsync(ms);
                ms.Position = 0;

                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.DecodePixelWidth = 180;
                bmp.StreamSource = ms;
                bmp.EndInit();
                bmp.Freeze();
                return bmp;
            }
            catch
            {
                return null;
            }
        }

        private static string FriendlyAppName(string sourceId)
        {
            string lower = sourceId.ToLowerInvariant();
            if (lower.Contains("spotify")) return "Spotify";
            if (lower.Contains("applemusic") || lower.Contains("itunes")) return "Apple Music";
            if (lower.Contains("chrome")) return "Chrome";
            if (lower.Contains("msedge") || lower.Contains("edge")) return "Edge";
            if (lower.Contains("firefox")) return "Firefox";
            if (lower.Contains("brave")) return "Brave";
            if (lower.Contains("opera")) return "Opera";
            if (lower.Contains("arc")) return "Arc";
            if (lower.Contains("vlc")) return "VLC";
            if (lower.Contains("tidal")) return "TIDAL";
            return "Now Playing";
        }

        private static bool IsLikelyVideoSource(string sourceId, string title, Windows.Media.MediaPlaybackType? kind)
        {
            if (kind == Windows.Media.MediaPlaybackType.Video) return true;
            string lower = sourceId.ToLowerInvariant();
            bool browser = lower.Contains("chrome") || lower.Contains("edge") || lower.Contains("firefox")
                           || lower.Contains("brave") || lower.Contains("opera") || lower.Contains("arc");
            return browser && !title.Contains("YouTube Music", StringComparison.OrdinalIgnoreCase);
        }

        public async Task TogglePlayPauseAsync()
        {
            try
            {
                if (_currentSession != null)
                {
                    await _currentSession.TryTogglePlayPauseAsync();
                }
            }
            catch
            {
                // Ignore command failure
            }
        }

        public async Task NextTrackAsync()
        {
            try
            {
                if (_currentSession != null)
                {
                    await _currentSession.TrySkipNextAsync();
                }
            }
            catch
            {
                // Ignore command failure
            }
        }

        public async Task PreviousTrackAsync()
        {
            try
            {
                if (_currentSession != null)
                {
                    await _currentSession.TrySkipPreviousAsync();
                }
            }
            catch
            {
                // Ignore command failure
            }
        }

        public async Task SeekAsync(double targetSeconds)
        {
            var session = _currentSession;
            if (session == null) return;

            double dur = Math.Max(0, Current.Duration.TotalSeconds);
            double clamped = dur > 0 ? Math.Clamp(targetSeconds, 0, dur) : Math.Max(0, targetSeconds);

            // Optimistically update local position so the bar never snaps back
            var optimistic = new MediaSnapshot
            {
                Title = Current.Title,
                Artist = Current.Artist,
                Album = Current.Album,
                AppName = Current.AppName,
                SourceAppId = Current.SourceAppId,
                IsVideo = Current.IsVideo,
                IsPlaying = Current.IsPlaying,
                Duration = Current.Duration,
                Position = TimeSpan.FromSeconds(clamped),
                PositionTimestampUtc = DateTime.UtcNow,
                Artwork = Current.Artwork,
                AccentColor = Current.AccentColor
            };
            Publish(optimistic);

            try
            {
                var timeline = session.GetTimelineProperties();
                long baseTicks = timeline?.StartTime.Ticks ?? 0;
                long seekTicks = baseTicks + TimeSpan.FromSeconds(clamped).Ticks;
                await session.TryChangePlaybackPositionAsync(seekTicks);
            }
            catch
            {
                // Some players restrict seeking
            }
        }

        public void Dispose()
        {
            _disposed = true;
            DetachCurrentSession();
            if (_manager != null)
            {
                _manager.CurrentSessionChanged -= OnCurrentSessionChanged;
                _manager.SessionsChanged -= OnSessionsChanged;
                _manager = null;
            }
        }
    }
}
