using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace Dimit {
    static class Theme {
        public static readonly Color Night = Color.FromArgb(25,23,36);
        public static readonly Color Surface = Color.FromArgb(43,40,57);
        public static readonly Color Ink = Color.FromArgb(247,244,252);
        public static readonly Color Muted = Color.FromArgb(188,182,205);
        public static readonly Color Peach = Color.FromArgb(255,179,131);
        public static readonly Color Border = Color.FromArgb(66,62,83);
        public static readonly Font Strong = new Font("Segoe UI Semibold",10);
        public static readonly Font Small = new Font("Segoe UI",9);

        [DllImport("dwmapi")]
        static extern int DwmSetWindowAttribute(IntPtr handle, int attribute, ref int value, int size);
        [DllImport("uxtheme", CharSet = CharSet.Unicode)]
        static extern int SetWindowTheme(IntPtr handle, string app, string id);

        public static void DarkTitle(Form form) {
            form.HandleCreated += (s,e) => {
                int enabled = 1;
                DwmSetWindowAttribute(form.Handle,20,ref enabled,4);
            };
        }

        public static void DarkControl(Control control) {
            control.HandleCreated += (s,e) => SetWindowTheme(control.Handle,"DarkMode_Explorer",null);
        }

        public static void Style(Control control) {
            control.ForeColor = Ink;
            if (control is Button) {
                var button = (Button)control;
                button.FlatStyle = FlatStyle.Flat;
                button.FlatAppearance.BorderSize = 0;
                button.FlatAppearance.MouseOverBackColor = Border;
                button.BackColor = Surface;
                button.Font = Strong;
                button.Cursor = Cursors.Hand;
                EventHandler reshape = (s,e) => {
                    if (button.Height < 12 || button.Width < 12) return;
                    using (var path = Rounded(button.ClientRectangle,button.Height/5))
                        button.Region = new Region(path);
                };
                button.SizeChanged += reshape;
                reshape(button,EventArgs.Empty);
            }
            if (control is ComboBox || control is NumericUpDown || control is DateTimePicker) {
                control.BackColor = Surface;
                DarkControl(control);
                var combo = control as ComboBox;
                if (combo != null) combo.FlatStyle = FlatStyle.Flat;
                var number = control as NumericUpDown;
                if (number != null) {
                    number.BorderStyle = BorderStyle.FixedSingle;
                    foreach (Control child in number.Controls) DarkControl(child);
                }
            }
            if (control is CheckBox) {
                var check = (CheckBox)control;
                check.FlatStyle = FlatStyle.Flat;
                check.FlatAppearance.CheckedBackColor = Peach;
                check.Cursor = Cursors.Hand;
            }
        }

        public static void Accent(Button button, bool selected) {
            button.BackColor = selected ? Peach : Surface;
            button.ForeColor = selected ? Night : Ink;
            button.FlatAppearance.MouseOverBackColor = selected ? Color.FromArgb(255,201,159) : Border;
        }

        public static GraphicsPath Rounded(Rectangle bounds, int radius) {
            var path = new GraphicsPath();
            int size = radius*2;
            path.AddArc(bounds.Left,bounds.Top,size,size,180,90);
            path.AddArc(bounds.Right-size,bounds.Top,size,size,270,90);
            path.AddArc(bounds.Right-size,bounds.Bottom-size,size,size,0,90);
            path.AddArc(bounds.Left,bounds.Bottom-size,size,size,90,90);
            path.CloseFigure();
            return path;
        }
    }

    sealed class Slider : TrackBar {
        readonly bool warm;
        public Slider(bool warm) {
            this.warm = warm;
            AutoSize = false;
            TickStyle = TickStyle.None;
            Cursor = Cursors.Hand;
            SetStyle(ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        }

        protected override void OnValueChanged(EventArgs e) {
            base.OnValueChanged(e);
            Invalidate();
        }

        protected override void OnMouseDown(MouseEventArgs e) {
            if (e.Button != MouseButtons.Left) return;
            Focus();
            Capture = true;
            MoveThumb(e.X);
        }

        protected override void OnMouseMove(MouseEventArgs e) {
            if (Capture && e.Button == MouseButtons.Left) MoveThumb(e.X);
        }

        protected override void OnMouseUp(MouseEventArgs e) {
            Capture = false;
            base.OnMouseUp(e);
        }

        void MoveThumb(int x) {
            int inset = Height/3;
            int position = Math.Max(0,Math.Min(Width-2*inset,x-inset));
            int value = (int)Math.Round(position*(double)Maximum/(Width-2*inset));
            if (Value == value) return;
            Value = value;
            OnScroll(EventArgs.Empty);
        }

        protected override void OnPaint(PaintEventArgs e) {
            var g = e.Graphics;
            g.Clear(Theme.Night);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            int radius = Height/3, center = Height/2;
            int thickness = Math.Max(6,Height/4);
            int x = radius + (int)Math.Round((Width-2*radius)*(double)Value/Maximum);
            var track = new Rectangle(radius,center-thickness/2,Width-2*radius,thickness);
            using (var path = Theme.Rounded(track,thickness/2))
            using (var gradient = new LinearGradientBrush(track,Theme.Peach,Color.White,0f)) {
                if (warm) {
                    gradient.InterpolationColors = new ColorBlend {
                        Colors = new[]{Color.FromArgb(245,64,64),Color.FromArgb(255,144,70),
                            Color.FromArgb(255,210,130),Color.FromArgb(255,241,213),Color.FromArgb(203,222,255)},
                        Positions = new[]{0f,.21f,.43f,.73f,1f}
                    };
                } else {
                    gradient.LinearColors = new[]{Theme.Border,Color.FromArgb(251,245,255)};
                }
                g.FillPath(gradient,path);
            }
            using (var edge = new Pen(Theme.Night,2))
            using (var fill = new SolidBrush(Theme.Ink)) {
                g.FillEllipse(fill,x-radius,center-radius,2*radius,2*radius);
                g.DrawEllipse(edge,x-radius,center-radius,2*radius,2*radius);
            }
            if (Focused && ShowFocusCues) ControlPaint.DrawFocusRectangle(g,ClientRectangle);
        }
    }
}
