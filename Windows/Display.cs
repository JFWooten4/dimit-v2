using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace Dimit {
    sealed class Veil : Form {
        public Veil(Rectangle bounds) {
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            Bounds = bounds;
            TopMost = true;
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams {
            get {
                var p = base.CreateParams;
                p.ExStyle |= 0x080000a0; // no activation, tool window, click-through
                return p;
            }
        }
        public void Tint(Color color, double opacity) {
            BackColor = color;
            Opacity = opacity;
            if (opacity > 0) Show();
            else Hide();
        }
    }

    sealed class Display : IDisposable {
        [DllImport("gdi32", CharSet = CharSet.Unicode)]
        static extern IntPtr CreateDC(string driver, string device, string output, IntPtr data);
        [DllImport("gdi32")] static extern bool DeleteDC(IntPtr dc);
        [DllImport("gdi32")] static extern bool GetDeviceGammaRamp(IntPtr dc, [Out] ushort[] ramp);
        [DllImport("gdi32")] static extern bool SetDeviceGammaRamp(IntPtr dc, ushort[] ramp);

        readonly IntPtr dc;
        readonly ushort[] original = new ushort[768];
        readonly bool readable;
        readonly Veil shade, tint;
        readonly Backlight backlight = new Backlight();
        readonly string device;
        readonly Microsoft.Win32.RegistryKey recovery = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(@"Software\Dimit\Gamma");
        bool changed;

        public bool Pwm(bool enabled) {
            return backlight.Set(shade.Bounds, enabled);
        }

        public Display(Screen screen) {
            device = screen.DeviceName;
            dc = CreateDC("DISPLAY", screen.DeviceName, null, IntPtr.Zero);
            readable = dc != IntPtr.Zero && GetDeviceGammaRamp(dc, original);
            var previous = recovery.GetValue(device) as byte[];
            if (readable && previous != null && previous.Length == 3072) {
                var last = new ushort[768];
                Buffer.BlockCopy(previous,1536,last,0,1536);
                if (System.Linq.Enumerable.SequenceEqual(last,original)) {
                    Buffer.BlockCopy(previous,0,original,0,1536);
                    changed = true;
                }
            }
            shade = new Veil(screen.Bounds);
            tint = new Veil(screen.Bounds);
            Restore();
        }

        // Same interpolation points as Display/WarmthCurve.swift.
        static readonly double[,] anchors = {
            {0,0,0}, {1000,.45,.08}, {1900,.585,.25}, {2700,.75,.5},
            {4000,.85,.7}, {6500,1,1}
        };
        static double Channel(int kelvin, int index) {
            for (int i = 1; i < anchors.GetLength(0); i++) {
                if (kelvin > anchors[i,0]) continue;
                double fraction = (kelvin - anchors[i-1,0]) / (anchors[i,0] - anchors[i-1,0]);
                return anchors[i-1,index] + fraction * (anchors[i,index] - anchors[i-1,index]);
            }
            return 1;
        }

        public bool Apply(int kelvin, int percent) {
            double green = Channel(kelvin, 1), blue = Channel(kelvin, 2);
            double dim = Math.Max(.30, percent / 100.0);
            var ramp = new ushort[768];
            double[] factors = {dim, dim * green, dim * blue};
            for (int i = 0; i < ramp.Length; i++)
                ramp[i] = (ushort)Math.Round(original[i] * factors[i / 256]);

            if (readable) {
                var snapshot = new byte[3072];
                Buffer.BlockCopy(original,0,snapshot,0,1536);
                Buffer.BlockCopy(ramp,0,snapshot,1536,1536);
                recovery.SetValue(device,snapshot);
            }
            if (readable && SetDeviceGammaRamp(dc, ramp)) {
                changed = true;
                // Drivers may quantize the requested ramp before storing it.
                if (GetDeviceGammaRamp(dc, ramp)) {
                    var saved = new byte[3072];
                    Buffer.BlockCopy(original,0,saved,0,1536);
                    Buffer.BlockCopy(ramp,0,saved,1536,1536);
                    recovery.SetValue(device,saved);
                }
                tint.Hide();
                shade.Tint(Color.Black, 1 - percent / (100 * dim));
                return true;
            }
            // Windows drivers can reject steep ramps, especially pure red.
            Restore();
            tint.Tint(Color.FromArgb(255, (int)(255 * green), 0), .55 * (1 - blue));
            shade.Tint(Color.Black, 1 - percent / 100.0);
            return false;
        }

        public bool Restore() {
            tint.Hide();
            shade.Hide();
            if (changed && SetDeviceGammaRamp(dc, original)) changed = false;
            if (readable && !changed) recovery.DeleteValue(device,false);
            return !changed;
        }

        public bool Verify() {
            var current = new ushort[768];
            if (!readable || !Apply(6000, 100) || !GetDeviceGammaRamp(dc, current)
                || current[767] >= original[767]) return false;
            if (!Restore() || !GetDeviceGammaRamp(dc, current)) return false;
            return System.Linq.Enumerable.SequenceEqual(original, current);
        }

        public void Dispose() {
            Restore();
            backlight.Dispose();
            recovery.Dispose();
            tint.Dispose();
            shade.Dispose();
            if (dc != IntPtr.Zero) DeleteDC(dc);
        }
    }
}
