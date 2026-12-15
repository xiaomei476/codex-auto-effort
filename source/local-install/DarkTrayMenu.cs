using System;
using System.Runtime.InteropServices;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public sealed class DarkTrayMenu : ContextMenuStrip
{
    readonly Font labelFont = new Font("Microsoft YaHei UI", 10.5f);
    readonly int unit;
    public DarkTrayMenu()
    {
        using (Graphics g = Graphics.FromHwnd(IntPtr.Zero))
            unit = (int)Math.Round(g.DpiX / 12);
        Font = labelFont;
        ShowImageMargin = false;
        ShowCheckMargin = false;
        BackColor = Color.FromArgb(32,32,32);
        ForeColor = Color.White;
        Padding = new Padding(unit);
        Renderer = new DarkRenderer();
        ItemAdded += delegate(object sender, ToolStripItemEventArgs e) {
            if (!(e.Item is ToolStripSeparator))
                e.Item.Padding = new Padding(unit, unit, unit, unit);
        };
    }
    public static Point PopupPoint(Point p, Rectangle area, Size size, int gap)
    {
        int x = p.X + gap;
        if (x + size.Width > area.Right) x = p.X - size.Width - gap;
        int y = p.Y - size.Height - gap;
        if (y < area.Top) y = p.Y + gap;
        return new Point(Math.Max(area.Left, Math.Min(x, area.Right-size.Width)),
                         Math.Max(area.Top, Math.Min(y, area.Bottom-size.Height)));
    }
    [StructLayout(LayoutKind.Sequential)]
    struct BoundsNative { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    struct MonitorInfo { public int Size; public BoundsNative Monitor, Work; public int Flags; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(Point point, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfoW(IntPtr monitor, ref MonitorInfo info);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out BoundsNative rect);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);
    Point click;
    protected override void OnOpening(System.ComponentModel.CancelEventArgs e)
    {
        // Explorer's callback can run in a DPI-virtualized window context.
        // Capture in the same physical coordinate space used by PlaceAt.
        IntPtr previous = SetThreadDpiAwarenessContext(new IntPtr(-4));
        try { if (!GetCursorPos(out click)) click = Cursor.Position; }
        finally { if (previous != IntPtr.Zero) SetThreadDpiAwarenessContext(previous); }
        base.OnOpening(e);
    }
    // Keep the monitor, final HWND size and destination in physical pixels.
    // WinForms may adjust a drop-down again after OnOpened on a scaled display.
    void PlaceAt(Point point)
    {
        IntPtr previous = SetThreadDpiAwarenessContext(new IntPtr(-4));
        try {
            var info = new MonitorInfo { Size = Marshal.SizeOf(typeof(MonitorInfo)) };
            BoundsNative r;
            if (!GetMonitorInfoW(MonitorFromPoint(point, 2), ref info) || !GetWindowRect(Handle, out r)) return;
            var a = info.Work;
            var dest = PopupPoint(point, Rectangle.FromLTRB(a.Left,a.Top,a.Right,a.Bottom),
                new Size(r.Right-r.Left,r.Bottom-r.Top), 6);
            // SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
            if (r.Left != dest.X || r.Top != dest.Y)
                SetWindowPos(Handle, IntPtr.Zero, dest.X,dest.Y,0,0,0x15);
        } finally { if (previous != IntPtr.Zero) SetThreadDpiAwarenessContext(previous); }
    }
    protected override void OnOpened(EventArgs e)
    {
        base.OnOpened(e);
        PlaceAt(click);
        BeginInvoke(new Action(delegate { if (!IsDisposed && Visible) PlaceAt(click); }));
        using (GraphicsPath path = new GraphicsPath()) {
            int d = 3*unit;
            path.AddArc(0,0,d,d,180,90);
            path.AddArc(Width-d,0,d,d,270,90);
            path.AddArc(Width-d,Height-d,d,d,0,90);
            path.AddArc(0,Height-d,d,d,90,90);
            path.CloseFigure();
            Region = new Region(path);
        }
    }
    protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        if (disposing) labelFont.Dispose();
    }
    sealed class DarkRenderer : ToolStripRenderer
    {
        protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e)
        { e.Graphics.Clear(e.ToolStrip.BackColor); }
        protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e)
        {
            if (e.Item.Selected && e.Item.Enabled)
                using (var brush = new SolidBrush(Color.FromArgb(57,57,57)))
                    e.Graphics.FillRectangle(brush, 0,0,e.Item.Width,e.Item.Height);
        }
        protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
        {
            var item = e.Item as ToolStripMenuItem;
            if (item != null && item.Checked)
                using (var brush = new SolidBrush(Color.Turquoise)) e.Graphics.FillEllipse(brush,3,e.Item.Height/2-3,6,6);
            var rect = new Rectangle(12,0,e.Item.Width-16,e.Item.Height);
            TextRenderer.DrawText(e.Graphics,e.Text,e.TextFont,rect,
                e.Item.Enabled ? Color.White : Color.Silver,
                TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.NoPrefix);
        }
        protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e)
        { e.Graphics.DrawLine(Pens.DimGray,0,e.Item.Height/2,e.Item.Width,e.Item.Height/2); }
    }
}