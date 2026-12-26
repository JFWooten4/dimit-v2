using System;
using System.Drawing;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;
using System.Runtime.InteropServices;
using Timer = System.Windows.Forms.Timer;

namespace Dimit {
    sealed class Panel : Form {
        [DllImport("user32")] static extern bool RegisterHotKey(IntPtr window, int id, int modifiers, int key);
        [DllImport("user32")] static extern bool UnregisterHotKey(IntPtr window, int id);
        [DllImport("user32")] static extern bool SetProcessDPIAware();

        readonly RegistryKey settings = Registry.CurrentUser.CreateSubKey(@"Software\Dimit");
        readonly NotifyIcon tray = new NotifyIcon();
        readonly Timer clock = new Timer { Interval = 10000 };
        readonly Timer reopen = new Timer { Interval = 250 };
        readonly Timer sleep = new Timer { Interval = 1000 };
        readonly Timer wake = new Timer { Interval = 250 };
        [StructLayout(LayoutKind.Sequential)]
        struct InputInfo {
            public uint Size, Tick;
        }
        [DllImport("user32")] static extern bool GetLastInputInfo(ref InputInfo info);
        InputInfo lastInput = new InputInfo { Size = 8 };
        readonly TrackBar warmth = new Slider(true) { Maximum = 6500, SmallChange = 50, LargeChange = 250 };
        readonly TrackBar brightness = new Slider(false) { Maximum = 100, SmallChange = 5, LargeChange = 10 };
        readonly Label temperature = new Label(), level = new Label(), status = new Label();
        readonly Button toggle = new Button();
        readonly Button[] presets = new Button[3];
        readonly Label warmthValue = new Label(), brightnessValue = new Label();
        readonly Image sky = Image.FromStream(typeof(Panel).Assembly.GetManifestResourceStream("Twilight"));
        readonly ComboBox schedule = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        readonly CheckBox startup = new CheckBox { Text = "Launch at login" };
        readonly string[] names = {"Day", "Evening", "Night"};
        readonly Schedule config;
        readonly TextCatalog text;
        DateTime suspended;
        readonly bool[] shortcuts = new bool[6];
        int presetIndex = -1;
        [DllImport("kernel32")] static extern uint SetThreadExecutionState(uint flags);
        Display[] displays;
        bool enabled, quitting, shortcutConflict;
        int lastKelvin = -1, lastPercent = -1;

        int Read(string key, int fallback, int max) {
            return Math.Max(0, Math.Min(max, (int)settings.GetValue(key, fallback)));
        }

        void Place(Control control, int x, int y, int width, int height) {
            Theme.Style(control);
            control.SetBounds(x, y, width, height);
            Controls.Add(control);
        }

        protected override void OnPaint(PaintEventArgs e) {
            base.OnPaint(e);
            float scale = ClientSize.Width/420f;
            var g = e.Graphics;
            g.DrawImage(sky,0,0,ClientSize.Width,168*scale);
            using (var font = new Font("Segoe UI Semibold",18))
            using (var line = new Pen(Theme.Border)) {
                g.DrawString("Dimit",font,Brushes.White,22*scale,16*scale);
                g.DrawLine(line,24*scale,387*scale,396*scale,387*scale);
                g.DrawLine(line,24*scale,504*scale,396*scale,504*scale);
            }
        }

        void SliderRow(Label label, Label value, TrackBar slider, int y) {
            Place(label,24,y,200,26);
            label.Font = Theme.Strong;
            Place(value,224,y,172,26);
            value.Font = Theme.Strong;
            value.ForeColor = Theme.Peach;
            value.TextAlign = ContentAlignment.TopRight;
            Place(slider,22,y+28,376,32);
        }

        public Panel(EventWaitHandle showRequest) {
            config = new Schedule(settings);
            text = new TextCatalog(config.Language);
            names[0] = text.Get("preset.day",names[0]);
            names[1] = text.Get("preset.evening",names[1]);
            names[2] = text.Get("preset.night",names[2]);
            startup.Text = text.Get("settings.launch_at_login",startup.Text);
            Text = "Dimit V2";
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            Font = new Font("Segoe UI", 10);
            AutoScaleMode = AutoScaleMode.Dpi;
            ClientSize = new Size(420, 562);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Theme.Night;
            DoubleBuffered = true;
            Theme.DarkTitle(this);
            Place(toggle,291,18,105,34);
            SliderRow(temperature,warmthValue,warmth,175);
            SliderRow(level,brightnessValue,brightness,253);
            warmth.AccessibleName = text.Get("main.warmth","Warmth");
            brightness.AccessibleName = text.Get("main.brightness","Brightness");
            temperature.Text = warmth.AccessibleName;
            level.Text = brightness.AccessibleName;
            var menu = new ContextMenuStrip();
            menu.Items.Add("Open Dimit", null, (s,e) => Open());
            menu.Items.Add("Toggle", null, (s,e) => Toggle());
            for (int i = 0; i < names.Length; i++) {
                int index = i;
                var preset = presets[i] = new Button { Text = names[i] };
                Place(preset, 24 + i * 126, 327, 120, 40);
                preset.Click += (s,e) => SelectPreset(index);
                menu.Items.Add(names[i], null, (s,e) => SelectPreset(index));
            }
            menu.Items.Add(text.Get("menu.restore_colours","Restore Colors"), null, (s,e) => RestoreColors());
            menu.Items.Add(text.Get("menu.settings","Settings"), null, (s,e) => ShowOptions());
            menu.Items.Add(text.Get("menu.quit","Quit"), null, (s,e) => Quit());
            menu.BackColor = Theme.Surface;
            menu.ForeColor = Theme.Ink;
            menu.ShowImageMargin = false;
            menu.RenderMode = ToolStripRenderMode.System;
            tray.Icon = Icon;
            tray.ContextMenuStrip = menu;
            tray.MouseClick += (s,e) => { if (e.Button == MouseButtons.Left) Open(); };
            schedule.Items.AddRange(new object[]{
                text.Get("schedule.manual","Manual"), text.Get("schedule.fixed","Fixed times"),
                text.Get("schedule.bell","Bell curve"), text.Get("schedule.sun","Sunset / sunrise")
            });
            Place(schedule, 24, 405, 180, 30);
            Place(startup, 216, 403, 185, 32);
            startup.Font = Theme.Small;
            var options = new Button { Text = text.Get("menu.settings","Settings") };
            var restore = new Button { Text = text.Get("menu.restore_colours","Restore Colors") };
            Place(options,24,451,180,36);
            Place(restore,216,451,180,36);
            options.Click += (s,e) => ShowOptions();
            restore.Click += (s,e) => RestoreColors();
            Place(status, 24, 515, 372, 44);
            status.Font = Theme.Small;
            status.ForeColor = Theme.Muted;
            warmth.Value = Read("Warmth", 4000, 6500);
            brightness.Value = Read("Brightness", 100, 100);
            enabled = Read("Enabled", 0, 1) == 1;
            schedule.SelectedIndex = Read("Schedule", 0, 3);
            using (var run = RunKey()) startup.Checked = run.GetValue("Dimit") != null;
            startup.CheckedChanged += (s,e) => {
                using (var run = RunKey()) {
                    if (startup.Checked) run.SetValue("Dimit", "\"" + Application.ExecutablePath + "\" --tray");
                    else run.DeleteValue("Dimit", false);
                }
            };
            toggle.Click += (s,e) => Toggle();
            warmth.Scroll += (s,e) => Manual();
            brightness.Scroll += (s,e) => Manual();
            brightness.MouseUp += (s,e) => ArmSleep();
            brightness.KeyUp += (s,e) => ArmSleep();
            schedule.SelectedIndexChanged += (s,e) => {
                lastPercent = -1;
                UpdateSchedule();
            };
            clock.Tick += (s,e) => {
                if (schedule.SelectedIndex != 0) UpdateSchedule();
            };
            sleep.Tick += (s,e) => {
                sleep.Stop();
                brightness.Value = 40;
                Apply();
                if (config.KeepAwake && GetLastInputInfo(ref lastInput)) {
                    SetThreadExecutionState(0x80000001);
                    wake.Start();
                }
                // Request monitor standby after the one-second grace period.
                DefWindowProc(Handle, 0x112, (IntPtr)0xf170, (IntPtr)2);
            };
            wake.Tick += (s,e) => {
                uint before = lastInput.Tick;
                if (!GetLastInputInfo(ref lastInput) || lastInput.Tick != before) ReleaseAwake();
            };
            RegisterShortcuts();
            tray.Visible = true;
            RefreshDisplays(null, EventArgs.Empty);
            SystemEvents.DisplaySettingsChanged += RefreshDisplays;
            SystemEvents.PowerModeChanged += PowerChanged;
            clock.Start();
            reopen.Tick += (s,e) => { if (showRequest.WaitOne(0)) Open(); };
            reopen.Start();
        }

        [DllImport("user32")] static extern IntPtr DefWindowProc(IntPtr window, int message, IntPtr command, IntPtr parameter);
        static RegistryKey RunKey() {
            return Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
        }

        void Open() {
            Show();
            WindowState = FormWindowState.Normal;
            Activate();
        }

        void ShowOptions() {
            Open();
            using (var dialog = new Options(config,names,text)) {
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                config.Save(settings);
                RegisterShortcuts();
                lastPercent = -1;
                UpdateSchedule();
            }
        }

        void RegisterShortcuts() {
            shortcutConflict = false;
            for (int i = 0; i < shortcuts.Length; i++)
                if (shortcuts[i]) UnregisterHotKey(Handle,i+1);
            for (int i = 0; i < shortcuts.Length; i++) {
                var key = config.Shortcuts[i];
                shortcuts[i] = key != Keys.None && RegisterHotKey(Handle,i+1,0x4003,(int)key);
                if (key != Keys.None && !shortcuts[i]) shortcutConflict = true;
            }
        }

        void RestoreColors() {
            enabled = false;
            Apply();
        }

        void Toggle() {
            enabled = !enabled;
            if (enabled && brightness.Value == 0) brightness.Value = 40;
            Apply();
        }

        void ArmSleep() {
            if (enabled && brightness.Value == 0) sleep.Start();
        }

        void Manual() {
            sleep.Stop();
            schedule.SelectedIndex = 0;
            Apply();
        }

        void SelectPreset(int index) {
            presetIndex = index;
            warmth.Value = config.Presets[index,0];
            brightness.Value = config.Presets[index,1];
            enabled = true;
            Manual();
        }

        void UpdateSchedule() {
            int mode = schedule.SelectedIndex;
            if (mode != 0) {
                int k, b;
                if (!config.Target(mode,DateTime.Now,out k,out b)) {
                    status.Text = "No sunrise or sunset today. Holding current values.";
                    return;
                }
                warmth.Value = k;
                brightness.Value = b;
            }
            Apply();
        }

        void ReleaseAwake() {
            wake.Stop();
            SetThreadExecutionState(0x80000000);
        }

        void Apply() {
            int k = warmth.Value, b = brightness.Value;
            if (b != 0 || !enabled) sleep.Stop();
            if (wake.Enabled && (!enabled || !config.KeepAwake)) ReleaseAwake();
            int target = enabled ? k : -1;
            if (lastKelvin == target && lastPercent == b && schedule.SelectedIndex != 0) return;
            lastKelvin = target;
            lastPercent = b;
            settings.SetValue("Enabled", enabled ? 1 : 0);
            settings.SetValue("Warmth", k);
            settings.SetValue("Brightness", b);
            settings.SetValue("Schedule", schedule.SelectedIndex);
            warmthValue.Text = k + " K" + (k == 0 ? "   Pure red" : "");
            brightnessValue.Text = b + "%";
            toggle.Text = enabled ? text.Get("main.off","Turn off") : text.Get("main.on","Turn on");
            Theme.Accent(toggle,enabled);

            for (int i = 0; i < presets.Length; i++)
                Theme.Accent(presets[i],enabled && config.Presets[i,0] == k && config.Presets[i,1] == b);
            tray.Text = enabled ? "Dimit • " + k + " K • " + b + "%" : "Dimit • Off";
            bool gamma = true, hardware = true;
            foreach (var display in displays) {
                hardware &= display.Pwm(enabled && config.Pwm);
                gamma &= enabled ? display.Apply(k, b == 0 ? 40 : b) : display.Restore();
            }
            status.Text = (enabled ? (gamma ? "Display gamma" : "Approximate color overlay") : "Off")
                + (shortcuts[0] ? "   •   Ctrl + Alt + " + config.Shortcuts[0] : "");
            if (shortcutConflict) status.Text += "\nShortcut unavailable";
            if (!hardware) status.Text += "\nBacklight control unavailable";
            else if (enabled && config.Pwm) status.Text += "\nPWM-Safe active";
            else if (schedule.SelectedIndex != 0 && config.Login && schedule.SelectedIndex != 3)
                status.Text += "\nSession started " + config.Session.ToShortTimeString();
        }

        void PowerChanged(object sender, PowerModeChangedEventArgs e) {
            if (e.Mode == PowerModes.Suspend) suspended = DateTime.Now;
            if (e.Mode == PowerModes.Resume) {
                if (suspended != default(DateTime) && DateTime.Now - suspended > TimeSpan.FromHours(2))
                    config.ResetSession();
                RefreshDisplays(sender, e);
            }
        }

        void RefreshDisplays(object sender, EventArgs e) {
            if (quitting) return;
            if (displays != null) foreach (var display in displays) display.Dispose();
            displays = Array.ConvertAll(Screen.AllScreens, screen => new Display(screen));
            lastPercent = -1;
            UpdateSchedule();
        }

        protected override void WndProc(ref Message message) {
            if (message.Msg == 0x10 && !quitting) {
                Hide();
                return;
            }
            if (message.Msg == 0x312) {
                int shortcut = message.WParam.ToInt32();
                if (shortcut == 1) Toggle();
                if (shortcut == 2) SelectPreset((presetIndex+1)%3);
                if (shortcut >= 3 && shortcut <= 6) {
                    if (shortcut <= 4) warmth.Value = Math.Max(0,Math.Min(6500,warmth.Value + (shortcut == 3 ? 50 : -50)));
                    else brightness.Value = Math.Max(1,Math.Min(100,brightness.Value + (shortcut == 5 ? 5 : -5)));
                    Manual();
                }
            }
            base.WndProc(ref message);
        }

        protected override bool ProcessCmdKey(ref Message message, Keys keyData) {
            if (keyData == (Keys.Control | Keys.Q)) {
                Quit();
                return true;
            }
            return base.ProcessCmdKey(ref message, keyData);
        }

        void Quit() {
            quitting = true;
            Close();
        }

        protected override void OnFormClosing(FormClosingEventArgs e) {
            if (!quitting && e.CloseReason == CloseReason.UserClosing) {
                e.Cancel = true;
                Hide();
                return;
            }
            quitting = true;
            SystemEvents.DisplaySettingsChanged -= RefreshDisplays;
            SystemEvents.PowerModeChanged -= PowerChanged;
            clock.Dispose();
            reopen.Dispose();
            sleep.Dispose();
            wake.Dispose();
            for (int i = 0; i < shortcuts.Length; i++)
                if (shortcuts[i]) UnregisterHotKey(Handle,i+1);
            SetThreadExecutionState(0x80000000);
            foreach (var display in displays) display.Dispose();
            sky.Dispose();
            tray.Dispose();
            settings.Dispose();
            base.OnFormClosing(e);
        }

        [STAThread]
        static int Main(string[] args) {
            bool first;
            using (var showRequest = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\DimitShow"))
            using (var mutex = new Mutex(true, @"Local\DimitV2", out first)) {
                if (!first) {
                    if (args.Length == 0) showRequest.Set();
                    return 2;
                }
                SetProcessDPIAware();
                Application.EnableVisualStyles();
                if (args.Length > 0 && args[0] == "--check") {
                    foreach (var screen in Screen.AllScreens)
                        using (var display = new Display(screen))
                            if (!display.Verify()) return 1;
                    return 0;
                }
                using (var panel = new Panel(showRequest)) {
                    if (args.Length == 0) panel.Open();
                    Application.Run(panel);
                }
                return 0;
            }
        }
    }
}
