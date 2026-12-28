using System;
using System.Drawing;
using System.Runtime.InteropServices;

namespace Dimit {
    sealed class Backlight : IDisposable {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct Monitor {
            public IntPtr Handle;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Name;
        }

        [DllImport("user32")] static extern IntPtr MonitorFromPoint(Point point, int flags);
        [DllImport("dxva2")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr display, out uint count);
        [DllImport("dxva2")] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr display, uint count, [Out] Monitor[] monitors);
        [DllImport("dxva2")] static extern bool DestroyPhysicalMonitors(uint count, Monitor[] monitors);
        [DllImport("dxva2")] static extern bool GetMonitorBrightness(IntPtr monitor, out uint min, out uint current, out uint max);
        [DllImport("dxva2")] static extern bool SetMonitorBrightness(IntPtr monitor, uint level);

        Monitor[] monitors;
        uint?[] saved;

        public bool Set(Rectangle bounds, bool enabled) {
            if (monitors == null) {
                if (!enabled) return true;
                var display = MonitorFromPoint(bounds.Location, 0);
                uint count;
                if (!GetNumberOfPhysicalMonitorsFromHMONITOR(display,out count) || count == 0) return false;
                var detected = new Monitor[count];
                if (!GetPhysicalMonitorsFromHMONITOR(display,count,detected)) return false;
                monitors = detected;
                saved = new uint?[count];
            }
            bool success = true;
            for (int i = 0; i < monitors.Length; i++) {
                var handle = monitors[i].Handle;
                if (enabled && !saved[i].HasValue) {
                    uint min, current, max;
                    if (GetMonitorBrightness(handle,out min,out current,out max)
                        && SetMonitorBrightness(handle,max)) saved[i] = current;
                    else success = false;
                }
                if (!enabled && saved[i].HasValue) {
                    if (SetMonitorBrightness(handle,saved[i].Value)) saved[i] = null;
                    else success = false;
                }
            }
            return success;
        }

        public void Dispose() {
            if (monitors == null) return;
            Set(Rectangle.Empty,false);
            DestroyPhysicalMonitors((uint)monitors.Length,monitors);
            monitors = null;
        }
    }
}
