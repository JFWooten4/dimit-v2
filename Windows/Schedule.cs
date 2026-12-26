using System;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Windows.Forms;
using Microsoft.Win32;

namespace Dimit {
    sealed class Schedule {
        public readonly int[,] Presets = {{4000,100},{2700,80},{0,40}};
        public int Day = 420, Evening = 1080, Bed = 1350, Peak = 780, Ramp = 20;
        public int LoginEvening = 660, LoginBed = 930, LoginPeak = 360;
        public int Low = 40, High = 100, PeakWarmth = 6500;
        public bool Login, Pwm, KeepAwake;
        public string Language;
        public readonly Keys[] Shortcuts = {Keys.Z, Keys.P, Keys.Up, Keys.Down, Keys.Right, Keys.Left};
        public double Latitude = 41.2995, Longitude = 69.2401;
        public DateTime Session;
        readonly RegistryKey preferences;

        [DllImport("advapi32", SetLastError = true)]
        static extern bool GetTokenInformation(IntPtr token, int type, IntPtr buffer, int size, out int length);

        static long LoginId() {
            using (var identity = WindowsIdentity.GetCurrent()) {
                int length;
                GetTokenInformation(identity.Token, 10, IntPtr.Zero, 0, out length);
                var buffer = Marshal.AllocHGlobal(length);
                try {
                    // TOKEN_STATISTICS starts with TokenId and AuthenticationId.
                    if (GetTokenInformation(identity.Token, 10, buffer, length, out length))
                        return Marshal.ReadInt64(buffer, 8);
                    return -1;
                } finally {
                    Marshal.FreeHGlobal(buffer);
                }
            }
        }

        public void ResetSession() {
            Session = DateTime.Now;
            preferences.SetValue("SessionStart", Session.Ticks, RegistryValueKind.QWord);
        }

        public Schedule(RegistryKey key) {
            preferences = key;
            Language = (string)key.GetValue("Language","system");
            for (int i = 0; i < Shortcuts.Length; i++)
                Shortcuts[i] = (Keys)(int)key.GetValue("Shortcut"+i,(int)Shortcuts[i]);
            long login = LoginId();
            long start = (long)key.GetValue("SessionStart", 0L);
            if (login != -1 && login == (long)key.GetValue("LoginId", -1L)
                && start > 0 && start <= DateTime.Now.Ticks) {
                Session = new DateTime(start);
            } else {
                key.SetValue("LoginId",login,RegistryValueKind.QWord);
                ResetSession();
            }
            foreach (var field in typeof(Schedule).GetFields()) {
                if (field.FieldType == typeof(int))
                    field.SetValue(this, (int)key.GetValue(field.Name, field.GetValue(this)));
                if (field.FieldType == typeof(bool))
                    field.SetValue(this, (int)key.GetValue(field.Name, 0) != 0);
            }
            Latitude = (int)key.GetValue("Latitude", 412995) / 10000.0;
            Longitude = (int)key.GetValue("Longitude", 692401) / 10000.0;
            for (int i = 0; i < 3; i++) {
                Presets[i,0] = (int)key.GetValue("K" + i, Presets[i,0]);
                Presets[i,1] = (int)key.GetValue("B" + i, Presets[i,1]);
            }
        }

        public void Save(RegistryKey key) {
            key.SetValue("Language",Language);
            for (int i = 0; i < Shortcuts.Length; i++)
                key.SetValue("Shortcut"+i,(int)Shortcuts[i]);
            foreach (var field in typeof(Schedule).GetFields()) {
                if (field.FieldType == typeof(int) || field.FieldType == typeof(bool))
                    key.SetValue(field.Name, Convert.ToInt32(field.GetValue(this)));
            }
            key.SetValue("Latitude", (int)Math.Round(Latitude * 10000));
            key.SetValue("Longitude", (int)Math.Round(Longitude * 10000));
            for (int i = 0; i < 3; i++) {
                key.SetValue("K" + i, Presets[i,0]);
                key.SetValue("B" + i, Presets[i,1]);
            }
        }

        // Two-pass solar position calculation from Features/SolarCalculator.swift.
        public DateTime? Solar(DateTime date, bool rise) {
            double rad = Math.PI / 180, minutes = 720;
            var midnight = DateTime.SpecifyKind(date.Date, DateTimeKind.Utc);
            for (int pass = 0; pass < 2; pass++) {
                double t = ((midnight - new DateTime(2000,1,1,12,0,0)).TotalDays + minutes/1440) / 36525;
                double l = (280.46646 + t*(36000.76983 + t*.0003032)) * rad;
                double m = (357.52911 + t*(35999.05029 - .0001537*t)) * rad;
                double e = .016708634 - t*(.000042037 + .0000001267*t);
                double omega = (125.04 - 1934.136*t)*rad;
                double epsilon = (23 + (26 + (21.448 - t*(46.815 + t*(.00059 - .001813*t)))/60)/60
                                  + .00256*Math.Cos(omega))*rad;
                double lambda = l + rad*(Math.Sin(m)*(1.914602 - t*(.004817 + .000014*t))
                    + Math.Sin(2*m)*(.019993 - .000101*t) + Math.Sin(3*m)*.000289
                    - .00569 - .00478*Math.Sin(omega));
                double declination = Math.Asin(Math.Sin(epsilon)*Math.Sin(lambda));
                double y = Math.Pow(Math.Tan(epsilon/2),2);
                double equation = y*Math.Sin(2*l) - 2*e*Math.Sin(m)
                    + 4*e*y*Math.Sin(m)*Math.Cos(2*l) - .5*y*y*Math.Sin(4*l)
                    - 1.25*e*e*Math.Sin(2*m);
                double lat = Latitude * rad;
                double angle = Math.Acos(Math.Cos(90.833*rad)/(Math.Cos(lat)*Math.Cos(declination))
                    - Math.Tan(lat)*Math.Tan(declination));
                if (double.IsNaN(angle)) return null;
                minutes = 720 - 4*Longitude - 4*(equation + (rise ? angle : -angle))/rad;
            }
            return midnight.AddMinutes(minutes).ToLocalTime();
        }

        public bool Target(int mode, DateTime now, out int kelvin, out int brightness) {
            bool relative = Login && mode != 3;
            double time = relative ? Math.Max(0,(now-Session).TotalMinutes) : now.TimeOfDay.TotalMinutes;
            double start = relative ? 0 : Day;
            double end = relative ? LoginBed : Bed;
            if (mode == 2) {
                double peak = relative ? LoginPeak : Peak;
                if (!relative && time < start) time += 1440;
                if (peak <= start) peak += 1440;
                if (end <= peak) end += 1440;
                double progress = time < peak ? (time-start)/(peak-start) : (end-time)/(end-peak);
                double mix = (1-Math.Cos(Math.PI*Math.Max(0,progress)))/2;
                kelvin = Blend(Presets[2,0], PeakWarmth, mix);
                brightness = Blend(Low, High, mix);
                return true;
            }
            double evening = relative ? LoginEvening : Evening;
            if (mode == 3) {
                var rise = Solar(now, true);
                var set = Solar(now, false);
                if (!rise.HasValue || !set.HasValue) {
                    kelvin = brightness = 0;
                    return false;
                }
                start = rise.Value.TimeOfDay.TotalMinutes;
                evening = set.Value.TimeOfDay.TotalMinutes;
                end = Math.Max(end, evening + 1.0/60);
            }
            int phase = time >= end || time < start ? 2 : time >= evening ? 1 : 0;
            double elapsed = time - new[]{start, evening, end}[phase];
            if (elapsed < 0) elapsed += 1440;
            double fraction = Ramp == 0 || (relative && phase == 0) ? 1 : Math.Min(1, elapsed/Ramp);
            int previous = (phase+2)%3;
            kelvin = Blend(Presets[previous,0], Presets[phase,0], fraction);
            brightness = Blend(Presets[previous,1], Presets[phase,1], fraction);
            return true;
        }

        static int Blend(int from, int to, double fraction) {
            return (int)Math.Round(from + (to-from)*fraction);
        }
    }
}
