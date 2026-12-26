using System;
using System.Drawing;
using System.Device.Location;
using System.Threading.Tasks;
using System.IO;
using System.Text.RegularExpressions;
using System.Windows.Forms;

namespace Dimit {
    sealed class Options : Form {
        readonly ListBox tabs = new ListBox {
            DrawMode = DrawMode.OwnerDrawFixed, ItemHeight = 48, BorderStyle = BorderStyle.None, IntegralHeight = false,
            BackColor = Theme.Surface, ForeColor = Theme.Muted
        };
        readonly System.Collections.Generic.List<System.Windows.Forms.Panel> pages = new System.Collections.Generic.List<System.Windows.Forms.Panel>();
        readonly Schedule config;
        readonly TextCatalog catalog;
        System.Windows.Forms.Panel page;
        int row;

        void Page(string title) {
            page = new System.Windows.Forms.Panel() { BackColor = Theme.Night, ForeColor = Theme.Ink };
            page.SetBounds(168,0,404,355);
            page.Visible = false;
            pages.Add(page);
            Controls.Add(page);
            tabs.Items.Add(title);
            row = 18;
        }

        void Place(Control control, int x, int width) {
            Theme.Style(control);
            if (control is DateTimePicker) Theme.DarkControl(control);
            if (control is Label && width > 300) control.ForeColor = Theme.Muted;
            control.SetBounds(x+8,row,width,28);
            page.Controls.Add(control);
        }

        void Label(string text) {
            Place(new Label { Text = text, TextAlign = ContentAlignment.MiddleLeft }, 12, 215);
        }

        NumericUpDown Number(int value, int max, int x = 235, int width = 130) {
            var number = new NumericUpDown { Maximum = max, Value = value };
            Place(number,x,width);
            return number;
        }

        NumericUpDown Field(string text, int value, int max) {
            Label(text);
            var field = Number(value,max);
            row += 36;
            return field;
        }

        CheckBox Check(string text, bool value) {
            var check = new CheckBox { Text = text, Checked = value };
            Place(check,12,355);
            row += 36;
            return check;
        }

        DateTimePicker Time(string text, int minutes) {
            Label(text);
            var picker = new DateTimePicker { Format = DateTimePickerFormat.Custom,
                CustomFormat = "HH:mm", ShowUpDown = true, Value = DateTime.Today.AddMinutes(minutes) };
            Place(picker,235,130);
            row += 36;
            return picker;
        }

        static int Minutes(DateTimePicker picker) {
            return (int)picker.Value.TimeOfDay.TotalMinutes;
        }

        NumericUpDown Coordinate(string text, double value, int max) {
            Label(text);
            var field = new NumericUpDown { Minimum = -max, Maximum = max, DecimalPlaces = 4,
                Increment = .1m, Value = (decimal)value };
            Place(field,235,130);
            row += 36;
            return field;
        }

        public Options(Schedule config, string[] names, TextCatalog text) {
            catalog = text;
            this.config = config;
            Text = text.Get("settings.title","Dimit settings");
            Font = new Font("Segoe UI", 10);
            AutoScaleMode = AutoScaleMode.Dpi;
            ClientSize = new Size(572,418);
            BackColor = Theme.Night;
            ForeColor = Theme.Ink;
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = MinimizeBox = false;
            StartPosition = FormStartPosition.CenterParent;
            Theme.DarkTitle(this);
            tabs.SetBounds(0,0,168,418);
            tabs.SelectedIndexChanged += (s,e) => {
                for (int i = 0; i < pages.Count; i++) pages[i].Visible = i == tabs.SelectedIndex;
                tabs.Invalidate();
            };
            tabs.DrawItem += (s,e) => {
                bool active = (e.State & DrawItemState.Selected) != 0;
                using (var brush = new SolidBrush(active ? Theme.Border : Theme.Surface))
                    e.Graphics.FillRectangle(brush,e.Bounds);
                if (active) using (var bar = new SolidBrush(Theme.Peach))
                    e.Graphics.FillRectangle(bar,0,e.Bounds.Y,3,e.Bounds.Height);
                var bounds = e.Bounds;
                bounds.X += 14;
                bounds.Width -= 18;
                TextRenderer.DrawText(e.Graphics,(string)tabs.Items[e.Index],Theme.Strong,bounds,
                    active ? Theme.Peach : Theme.Muted,TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
            };
            Controls.Add(tabs);
            var save = new Button { Text = "Save", Bounds = new Rectangle(341,367,100,35) };
            var cancel = new Button { Text = "Cancel", Bounds = new Rectangle(449,367,100,35), DialogResult = DialogResult.Cancel };
            Theme.Style(save);
            Theme.Style(cancel);
            Theme.Accent(save,true);
            Controls.AddRange(new Control[]{save,cancel});
            AcceptButton = save;
            CancelButton = cancel;

            Page(text.Get("settings.presets_title","Presets"));
            Place(new Label { Text = "Preset" },12,122);
            Place(new Label { Text = "Warmth (K)" },142,110);
            Place(new Label { Text = "Brightness (%)" },267,115);
            row += 42;
            var values = new NumericUpDown[3,2];
            for (int i = 0; i < 3; i++) {
                Place(new Label { Text = names[i] },12,122);
                values[i,0] = Number(config.Presets[i,0],6500,142,100);
                values[i,1] = Number(config.Presets[i,1],100,267,100);
                values[i,1].Minimum = 1;
                row += 46;
            }
            Page(text.Get("schedule.title","Schedule"));
            var day = Time("Day / wake",config.Day);
            var peak = Time("Bell curve peak",config.Peak);
            var evening = Time("Evening",config.Evening);
            var bed = Time("Bedtime",config.Bed);
            var ramp = Field("Transition (minutes)",config.Ramp,180);
            var low = Field("Low brightness (%)",config.Low,100);
            var high = Field("Peak brightness (%)",config.High,100);
            var warmth = Field("Peak warmth (K)",config.PeakWarmth,6500);
            low.Minimum = high.Minimum = 1;

            Page("Login");
            var login = Check("Start a single cycle when Dimit launches",config.Login);
            var loginPeak = Field("Peak (minutes after start)",config.LoginPeak,2880);
            var loginEvening = Field("Evening (minutes after start)",config.LoginEvening,2880);
            var loginBed = Field("Bedtime (minutes after start)",config.LoginBed,2880);
            Place(new Label { Text = "Applies to fixed times and bell curve. A sleep longer than two hours restarts the cycle." },12,355);
            page.Controls[page.Controls.Count-1].Height = 78;

            Page("Solar");
            Place(new Label { Text = "City", Font = Theme.Strong },12,353);
            row += 30;
            var cities = new ComboBox {
                DropDownStyle = ComboBoxStyle.DropDownList, AccessibleName = "City", MaxDropDownItems = 9
            };
            Place(cities,12,353);
            row += 48;
            var latitude = Coordinate("Latitude",config.Latitude,90);
            var longitude = Coordinate("Longitude",config.Longitude,180);
            var coordinates = new System.Collections.Generic.List<Tuple<decimal,decimal>>();
            cities.Items.Add("Custom coordinates");
            using (var reader = new StreamReader(typeof(Options).Assembly.GetManifestResourceStream("Cities"))) {
                foreach (Match city in Regex.Matches(reader.ReadToEnd(),
                    @"City\(id: ""(\w+)"".*?latitude: ([-.\d]+), longitude: ([-.\d]+)")) {
                    string name = catalog.Get("schedule.city." + city.Groups[1].Value,
                        System.Globalization.CultureInfo.InvariantCulture.TextInfo.ToTitleCase(city.Groups[1].Value.Replace('_',' ')));
                    cities.Items.Add(name);
                    decimal lat = decimal.Parse(city.Groups[2].Value,System.Globalization.CultureInfo.InvariantCulture);
                    decimal lon = decimal.Parse(city.Groups[3].Value,System.Globalization.CultureInfo.InvariantCulture);
                    coordinates.Add(Tuple.Create(lat,lon));
                }
            }
            EventHandler matchCity = (s,e) => {
                var point = Tuple.Create(latitude.Value,longitude.Value);
                cities.SelectedIndex = coordinates.IndexOf(point) + 1;
            };
            matchCity(this,EventArgs.Empty);
            latitude.ValueChanged += matchCity;
            longitude.ValueChanged += matchCity;
            cities.SelectionChangeCommitted += (s,e) => {
                if (cities.SelectedIndex <= 0) return;
                var point = coordinates[cities.SelectedIndex-1];
                latitude.Value = point.Item1;
                longitude.Value = point.Item2;
            };
            row += 10;
            var location = new Button { Text = text.Get("schedule.use_location","Use my location") };
            Place(location,12,353);
            location.Click += async (s,e) => {
                location.Enabled = false;
                using (var watcher = new GeoCoordinateWatcher()) {
                    var point = await Task.Run(() => watcher.TryStart(false,TimeSpan.FromSeconds(10))
                        ? watcher.Position.Location : GeoCoordinate.Unknown);
                    if (IsDisposed) return;
                    location.Enabled = true;
                    if (point.IsUnknown) {
                        MessageBox.Show(this,text.Get("schedule.location_failed","Location unavailable. Choose a city or enter coordinates."));
                        return;
                    }
                    latitude.Value = Math.Round((decimal)point.Latitude,4);
                    longitude.Value = Math.Round((decimal)point.Longitude,4);
                }
            };
            Page(text.Get("settings.tab.displays","Display"));
            var pwm = Check("PWM-Safe (DDC/CI backlight at maximum)",config.Pwm);
            var awake = Check("Keep PC awake at 0% brightness",config.KeepAwake);
            var note = new Label { Text = "PWM-Safe requires a compatible monitor. Dimit restores the previous hardware brightness when disabled or closed." };
            Place(note,12,350);
            note.Height = 100;
            row += 110;
            Label(text.Get("settings.language","Language"));
            var language = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
            Place(language,235,130);
            language.Items.AddRange(new object[]{"System","English","Русский","Oʻzbekcha"});
            var codes = new[]{"system","en","ru","uz"};
            language.SelectedIndex = Math.Max(0,Array.IndexOf(codes,config.Language));
            row += 36;
            Place(new Label { Text = "Restart Dimit after changing language." },12,355);
            Page(text.Get("settings.hotkeys","Shortcuts"));
            var actions = new[]{"Toggle", "Cycle presets", "Warmer", "Cooler", "Brighter", "Dimmer"};
            var inputs = new ComboBox[actions.Length];
            for (int i = 0; i < inputs.Length; i++) {
                Label(actions[i]);
                var input = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
                input.Items.Add(Keys.None);
                input.Items.AddRange(new object[]{Keys.Up,Keys.Down,Keys.Left,Keys.Right});
                for (int key = (int)Keys.A; key <= (int)Keys.Z; key++) input.Items.Add((Keys)key);
                input.SelectedItem = config.Shortcuts[i];
                Place(input,235,130);
                inputs[i] = input;
                row += 36;
            }
            Place(new Label { Text = "Hold Ctrl + Alt with the selected key. None disables a shortcut." },12,355);
            page.Controls[page.Controls.Count-1].Height = 60;
            tabs.SelectedIndex = 0;
            save.Click += (s,e) => {
                var chosen = new System.Collections.Generic.HashSet<Keys>();
                foreach (var input in inputs) {
                    var key = (Keys)input.SelectedItem;
                    if (key != Keys.None && !chosen.Add(key)) {
                        MessageBox.Show(this,"Choose a different key for each shortcut.");
                        return;
                    }
                }
                if (Minutes(day) >= Minutes(evening) || Minutes(evening) >= Minutes(bed)
                    || Minutes(day) >= Minutes(peak) || Minutes(peak) >= Minutes(bed)
                    || loginPeak.Value <= 0 || loginEvening.Value <= 0
                    || loginBed.Value <= Math.Max(loginPeak.Value,loginEvening.Value) || low.Value > high.Value) {
                    MessageBox.Show(this,"Day must precede peak and evening, followed by bedtime. Low brightness must be at or below peak.","Check schedule");
                    return;
                }
                for (int i = 0; i < 3; i++)
                    for (int j = 0; j < 2; j++) config.Presets[i,j] = (int)values[i,j].Value;
                config.Day = Minutes(day);
                config.Peak = Minutes(peak);
                config.Evening = Minutes(evening);
                config.Bed = Minutes(bed);
                config.Ramp = (int)ramp.Value;
                config.Low = (int)low.Value;
                config.High = (int)high.Value;
                config.PeakWarmth = (int)warmth.Value;
                config.Login = login.Checked;
                config.LoginPeak = (int)loginPeak.Value;
                config.LoginEvening = (int)loginEvening.Value;
                config.LoginBed = (int)loginBed.Value;
                config.Latitude = (double)latitude.Value;
                config.Longitude = (double)longitude.Value;
                config.Language = codes[language.SelectedIndex];
                for (int i = 0; i < inputs.Length; i++) config.Shortcuts[i] = (Keys)inputs[i].SelectedItem;
                config.Pwm = pwm.Checked;
                config.KeepAwake = awake.Checked;
                DialogResult = DialogResult.OK;
            };
        }
    }
}
