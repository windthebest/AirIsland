using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;

namespace AirIsland.UI
{
    /// <summary>
    /// 6-bar Apple Dynamic Island audio waveform rendered with WPF Storyboard animations
    /// on the composition thread (0% UI-thread polling overhead).
    /// </summary>
    public sealed class WaveformControl : StackPanel
    {
        private static readonly double[] Weights = { 0.52, 0.84, 1.00, 0.90, 0.70, 0.46 };
        private static readonly double[] Durations = { 0.76, 0.62, 0.70, 0.58, 0.74, 0.66 };
        private static readonly double[] Offsets = { 0.05, 0.22, 0.41, 0.14, 0.53, 0.31 };

        private readonly Rectangle[] _bars = new Rectangle[6];
        private readonly ScaleTransform[] _scales = new ScaleTransform[6];
        private Storyboard? _storyboard;
        private bool _isPlaying;
        private double _barHeight = 16.0;

        public WaveformControl()
        {
            Orientation = Orientation.Horizontal;
            VerticalAlignment = VerticalAlignment.Center;
            HorizontalAlignment = HorizontalAlignment.Center;
            BuildBars();
        }

        private void BuildBars()
        {
            Children.Clear();
            var brush = new SolidColorBrush(Color.FromRgb(250, 87, 133));

            for (int i = 0; i < 6; i++)
            {
                var scale = new ScaleTransform(1.0, 0.2);
                _scales[i] = scale;

                double maxH = Math.Max(4.0, _barHeight * Weights[i]);
                var rect = new Rectangle
                {
                    Width = 2.4,
                    Height = maxH,
                    RadiusX = 1.2,
                    RadiusY = 1.2,
                    Fill = brush,
                    Margin = new Thickness(i == 0 ? 0 : 2.0, 0, 0, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    RenderTransformOrigin = new Point(0.5, 0.5),
                    RenderTransform = scale
                };

                _bars[i] = rect;
                Children.Add(rect);
            }
        }

        public void Configure(bool isPlaying, Color tint, double height)
        {
            bool heightChanged = Math.Abs(height - _barHeight) > 0.1;
            _barHeight = height;

            var brush = new SolidColorBrush(tint);
            brush.Freeze();

            for (int i = 0; i < 6; i++)
            {
                _bars[i].Fill = brush;
                if (heightChanged)
                {
                    _bars[i].Height = Math.Max(4.0, _barHeight * Weights[i]);
                }
            }

            if (isPlaying == _isPlaying && !heightChanged) return;
            _isPlaying = isPlaying;

            _storyboard?.Stop(this);
            _storyboard = null;

            if (!isPlaying)
            {
                for (int i = 0; i < 6; i++)
                {
                    double minScale = Math.Max(0.18, 2.6 / Math.Max(4.0, _barHeight * Weights[i]));
                    _scales[i].BeginAnimation(ScaleTransform.ScaleYProperty, null);
                    _scales[i].ScaleY = minScale;
                }
                return;
            }

            var sb = new Storyboard { RepeatBehavior = RepeatBehavior.Forever };
            for (int i = 0; i < 6; i++)
            {
                double maxH = Math.Max(4.0, _barHeight * Weights[i]);
                double minScale = Math.Max(0.18, 2.6 / maxH);
                double dur = Durations[i];

                var kf = new DoubleAnimationUsingKeyFrames
                {
                    Duration = TimeSpan.FromSeconds(dur),
                    BeginTime = TimeSpan.FromSeconds(-Offsets[i]),
                    RepeatBehavior = RepeatBehavior.Forever
                };
                var ease = new SineEase { EasingMode = EasingMode.EaseInOut };
                kf.KeyFrames.Add(new EasingDoubleKeyFrame(minScale + 0.12, KeyTime.FromPercent(0.00), ease));
                kf.KeyFrames.Add(new EasingDoubleKeyFrame(0.98, KeyTime.FromPercent(0.28), ease));
                kf.KeyFrames.Add(new EasingDoubleKeyFrame(0.42, KeyTime.FromPercent(0.55), ease));
                kf.KeyFrames.Add(new EasingDoubleKeyFrame(0.86, KeyTime.FromPercent(0.80), ease));
                kf.KeyFrames.Add(new EasingDoubleKeyFrame(minScale + 0.12, KeyTime.FromPercent(1.00), ease));

                _scales[i].BeginAnimation(ScaleTransform.ScaleYProperty, kf);
            }
            _storyboard = sb;
        }
    }
}
