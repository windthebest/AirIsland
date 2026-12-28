using System;
using System.Windows;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;

namespace AirIsland.Services
{
    /// <summary>
    /// Event-driven Windows CoreAudio (WASAPI) output device and master volume monitor.
    /// Zero polling: receives hardware volume & default audio endpoint changes via MMDevice callbacks.
    /// </summary>
    public sealed class WindowsAudioMonitor : IMMNotificationClient, IDisposable
    {
        private MMDeviceEnumerator? _enumerator;
        private MMDevice? _defaultDevice;
        private bool _suppressNextVolumeEvent;
        private bool _disposed;

        public string DeviceName { get; private set; } = "Speakers";
        public float Volume { get; private set; } = 0.5f;
        public bool IsMuted { get; private set; }

        public event Action<float, bool>? VolumeChanged;
        public event Action<string>? OutputDeviceChanged;

        public WindowsAudioMonitor()
        {
            try
            {
                _enumerator = new MMDeviceEnumerator();
                _enumerator.RegisterEndpointNotificationCallback(this);
                AttachDefaultDevice(notify: false);
            }
            catch
            {
                // Gracefully degrade on systems without an active audio endpoint
            }
        }

        private void AttachDefaultDevice(bool notify)
        {
            if (_disposed || _enumerator == null) return;
            try
            {
                DetachDefaultDevice();
                var dev = _enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
                _defaultDevice = dev;

                string nextName = dev.FriendlyName;
                bool nameChanged = !string.Equals(nextName, DeviceName, StringComparison.Ordinal);
                DeviceName = string.IsNullOrWhiteSpace(nextName) ? "Speakers" : nextName;

                Volume = Math.Clamp(dev.AudioEndpointVolume.MasterVolumeLevelScalar, 0f, 1f);
                IsMuted = dev.AudioEndpointVolume.Mute;
                dev.AudioEndpointVolume.OnVolumeNotification += OnVolumeNotification;

                if (notify && nameChanged)
                {
                    string captured = DeviceName;
                    Application.Current?.Dispatcher.BeginInvoke(() => OutputDeviceChanged?.Invoke(captured));
                }
            }
            catch
            {
                // No active render endpoint
            }
        }

        private void DetachDefaultDevice()
        {
            if (_defaultDevice == null) return;
            try
            {
                _defaultDevice.AudioEndpointVolume.OnVolumeNotification -= OnVolumeNotification;
                _defaultDevice.Dispose();
            }
            catch
            {
                // Already disposed
            }
            _defaultDevice = null;
        }

        private void OnVolumeNotification(AudioVolumeNotificationData data)
        {
            if (_disposed) return;
            float nextVol = Math.Clamp(data.MasterVolume, 0f, 1f);
            bool nextMuted = data.Muted;
            bool changed = Math.Abs(nextVol - Volume) > 0.005f || nextMuted != IsMuted;

            Volume = nextVol;
            IsMuted = nextMuted;

            if (_suppressNextVolumeEvent)
            {
                _suppressNextVolumeEvent = false;
                return;
            }

            if (changed)
            {
                Application.Current?.Dispatcher.BeginInvoke(() => VolumeChanged?.Invoke(nextVol, nextMuted));
            }
        }

        public void SetVolume(float level)
        {
            float clamped = Math.Clamp(level, 0f, 1f);
            Volume = clamped;
            IsMuted = clamped <= 0.001f;

            if (_defaultDevice == null) return;
            try
            {
                _suppressNextVolumeEvent = true;
                _defaultDevice.AudioEndpointVolume.MasterVolumeLevelScalar = clamped;
                _defaultDevice.AudioEndpointVolume.Mute = IsMuted;
            }
            catch
            {
                _suppressNextVolumeEvent = false;
            }
        }

        public string DeviceGlyph
        {
            get
            {
                string lower = DeviceName.ToLowerInvariant();
                if (lower.Contains("airpods") || lower.Contains("buds") || lower.Contains("headphone") || lower.Contains("headset"))
                    return "\uE7F6"; // Headphones glyph (Segoe MDL2 / Fluent)
                if (lower.Contains("hdmi") || lower.Contains("display") || lower.Contains("monitor"))
                    return "\uE7F4"; // Display glyph
                return "\uE7F5"; // Speakers glyph
            }
        }

        // IMMNotificationClient
        public void OnDefaultDeviceChanged(DataFlow flow, Role role, string defaultDeviceId)
        {
            if (flow == DataFlow.Render && role == Role.Multimedia)
            {
                Application.Current?.Dispatcher.BeginInvoke(() => AttachDefaultDevice(notify: true));
            }
        }

        public void OnDeviceStateChanged(string deviceId, DeviceState newState) { }
        public void OnDeviceAdded(string pwstrDeviceId) { }
        public void OnDeviceRemoved(string deviceId) { }
        public void OnPropertyValueChanged(string pwstrDeviceId, PropertyKey key) { }

        public void Dispose()
        {
            _disposed = true;
            DetachDefaultDevice();
            if (_enumerator != null)
            {
                try { _enumerator.UnregisterEndpointNotificationCallback(this); } catch { }
                _enumerator.Dispose();
                _enumerator = null;
            }
        }
    }
}
