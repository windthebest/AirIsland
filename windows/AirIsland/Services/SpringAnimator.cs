using System;
using System.Diagnostics;
using System.Windows.Media;

namespace AirIsland.Services
{
    /// <summary>
    /// Damped harmonic spring oscillator calibrated to Apple CenterHUD constants
    /// (expand dampingRatio = 0.694, collapse = 0.80, hover = 0.72).
    /// Auto-pauses when settled so idle CPU usage stays at 0%.
    /// </summary>
    public sealed class SpringValue
    {
        public double Current { get; private set; }
        public double Target { get; private set; }
        public double Velocity { get; private set; }
        public double Response { get; set; } = 0.44;
        public double DampingRatio { get; set; } = 0.694;

        public bool IsSettled =>
            Math.Abs(Target - Current) < 0.08 && Math.Abs(Velocity) < 0.08;

        public SpringValue(double initial)
        {
            Current = initial;
            Target = initial;
        }

        public void Snap(double value)
        {
            Current = value;
            Target = value;
            Velocity = 0;
        }

        public void AnimateTo(double target, double response = 0.44, double dampingRatio = 0.694)
        {
            Target = target;
            Response = Math.Max(0.08, response);
            DampingRatio = Math.Clamp(dampingRatio, 0.35, 1.2);
        }

        public void Impulse(double velocity)
        {
            Velocity += velocity;
        }

        public bool Step(double dt)
        {
            if (IsSettled)
            {
                Current = Target;
                Velocity = 0;
                return false;
            }

            double clampedDt = Math.Min(dt, 1.0 / 30.0);
            double omega = 2.0 * Math.PI / Response;
            double zeta = DampingRatio;
            double x = Current - Target;
            double accel = -2.0 * zeta * omega * Velocity - omega * omega * x;

            Velocity += accel * clampedDt;
            Current += Velocity * clampedDt;

            if (IsSettled)
            {
                Current = Target;
                Velocity = 0;
                return false;
            }
            return true;
        }
    }

    public sealed class SpringEngine : IDisposable
    {
        private readonly Action<double> _onTick;
        private readonly Stopwatch _clock = new Stopwatch();
        private double _lastTime;
        private bool _running;

        public SpringEngine(Action<double> onTick)
        {
            _onTick = onTick;
        }

        public void Wake()
        {
            if (_running) return;
            _running = true;
            _clock.Restart();
            _lastTime = 0;
            CompositionTarget.Rendering += OnRender;
        }

        public void Sleep()
        {
            if (!_running) return;
            _running = false;
            CompositionTarget.Rendering -= OnRender;
            _clock.Stop();
        }

        private void OnRender(object? sender, EventArgs e)
        {
            double now = _clock.Elapsed.TotalSeconds;
            double dt = Math.Max(0.001, now - _lastTime);
            _lastTime = now;
            _onTick(dt);
        }

        public void Dispose()
        {
            Sleep();
        }
    }
}
