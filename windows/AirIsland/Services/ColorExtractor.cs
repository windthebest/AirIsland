using System;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace AirIsland.Services
{
    /// <summary>
    /// Extracts a vibrant Apple Music-style dominant accent color from album art
    /// so the waveform and subtle ambient glow adapt to the active track.
    /// </summary>
    public static class ColorExtractor
    {
        public static readonly Color DefaultAccent = Color.FromRgb(250, 87, 133);

        public static Color ExtractDominantAccent(BitmapSource? source)
        {
            if (source == null || source.PixelWidth <= 0 || source.PixelHeight <= 0)
            {
                return DefaultAccent;
            }

            try
            {
                var scaled = new TransformedBitmap(
                    source,
                    new ScaleTransform(
                        12.0 / Math.Max(1, source.PixelWidth),
                        12.0 / Math.Max(1, source.PixelHeight)));
                var bgra = new FormatConvertedBitmap(scaled, PixelFormats.Bgra32, null, 0);

                int w = Math.Max(1, bgra.PixelWidth);
                int h = Math.Max(1, bgra.PixelHeight);
                int stride = w * 4;
                byte[] pixels = new byte[stride * h];
                bgra.CopyPixels(pixels, stride, 0);

                double bestScore = -1;
                double bestR = 0.98, bestG = 0.34, bestB = 0.52;

                for (int i = 0; i < pixels.Length; i += 4)
                {
                    double b = pixels[i] / 255.0;
                    double g = pixels[i + 1] / 255.0;
                    double r = pixels[i + 2] / 255.0;
                    double a = pixels[i + 3] / 255.0;
                    if (a < 0.5) continue;

                    double maxC = Math.Max(r, Math.Max(g, b));
                    double minC = Math.Min(r, Math.Min(g, b));
                    double sat = maxC > 0 ? (maxC - minC) / maxC : 0;
                    double lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;

                    double score = sat * 2.2 + (lum > 0.25 && lum < 0.88 ? 0.8 : 0.1);
                    if (score > bestScore)
                    {
                        bestScore = score;
                        bestR = r;
                        bestG = g;
                        bestB = b;
                    }
                }

                RgbToHsv(bestR, bestG, bestB, out double hue, out double s, out double v);
                s = Math.Clamp(Math.Max(s, 0.45), 0.0, 1.0);
                v = Math.Clamp(Math.Max(v, 0.78), 0.0, 1.0);
                HsvToRgb(hue, s, v, out double outR, out double outG, out double outB);

                return Color.FromRgb(
                    (byte)Math.Clamp(Math.Round(outR * 255.0), 0, 255),
                    (byte)Math.Clamp(Math.Round(outG * 255.0), 0, 255),
                    (byte)Math.Clamp(Math.Round(outB * 255.0), 0, 255));
            }
            catch
            {
                return DefaultAccent;
            }
        }

        private static void RgbToHsv(double r, double g, double b, out double h, out double s, out double v)
        {
            double max = Math.Max(r, Math.Max(g, b));
            double min = Math.Min(r, Math.Min(g, b));
            double delta = max - min;

            v = max;
            s = max <= 0 ? 0 : delta / max;

            if (delta <= 0.0001)
            {
                h = 0;
                return;
            }

            if (Math.Abs(max - r) < 0.0001)
                h = 60.0 * (((g - b) / delta) % 6.0);
            else if (Math.Abs(max - g) < 0.0001)
                h = 60.0 * (((b - r) / delta) + 2.0);
            else
                h = 60.0 * (((r - g) / delta) + 4.0);

            if (h < 0) h += 360.0;
        }

        private static void HsvToRgb(double h, double s, double v, out double r, out double g, out double b)
        {
            double c = v * s;
            double x = c * (1.0 - Math.Abs((h / 60.0) % 2.0 - 1.0));
            double m = v - c;

            (double r1, double g1, double b1) = h switch
            {
                < 60 => (c, x, 0.0),
                < 120 => (x, c, 0.0),
                < 180 => (0.0, c, x),
                < 240 => (0.0, x, c),
                < 300 => (x, 0.0, c),
                _ => (c, 0.0, x)
            };

            r = r1 + m;
            g = g1 + m;
            b = b1 + m;
        }
    }
}
