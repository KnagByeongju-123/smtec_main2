// 2>nul||@goto :batch
/*
:batch
@echo off
rem Kiosk material input helper. Keep this part ASCII. The C# source below is compiled on this PC.
setlocal
cls
title Kiosk helper setup
set "OUT=%LOCALAPPDATA%\SMTEC\KioskInput"
if not defined LOCALAPPDATA set "OUT=%APPDATA%\SMTEC\KioskInput"
set "CSC="
for %%V in (v4.0.30319 v3.5) do if not defined CSC if exist "%WINDIR%\Microsoft.NET\Framework\%%V\csc.exe" set "CSC=%WINDIR%\Microsoft.NET\Framework\%%V\csc.exe"
if not defined CSC goto nocsc
if not exist "%OUT%" md "%OUT%"
echo.
echo   Preparing... please wait.
"%CSC%" /nologo /codepage:65001 /optimize+ /target:winexe /platform:anycpu /r:System.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll "/out:%OUT%\setup.exe" "%~f0" >"%OUT%\build.txt" 2>&1
if errorlevel 1 goto bad
start "" "%OUT%\setup.exe"
exit /b 0
:nocsc
echo.
echo   .NET Framework was not found on this PC. Nothing was installed.
pause
exit /b 1
:bad
echo.
echo   Setup failed. Please send a photo of this screen.
echo.
type "%OUT%\build.txt"
pause
exit /b 1
*/
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

/* 소재 자동투입 (키오스크용)
   휴대폰으로 코일 QR 을 찍으면, 이 프로그램이 PIMMES 키오스크의 [원소재 투입] → [투입장착]을 대신 누른다.
   · PIMMES 는 고치지 않는다. 화면을 보고 단추만 누른다. PIMMES DB 에는 접속하지 않는다.
   · 처음에는 보기만 한다. 사람이 한 번 누르는 것을 보고 익힌 뒤, 서버 설정(mes_input_link_v1)이 켜져야 누른다.
   · 설명: sql/kiosk_input_spec.md */
/* ───────────── 윈도우 함수 ───────────── */
static class W
{
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; public Rectangle Q { get { return Rectangle.FromLTRB(L, T, R, B); } } }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; public POINT(int x, int y) { X = x; Y = y; } }
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUT { public uint Size, Time; }
    [StructLayout(LayoutKind.Sequential)] struct BMI { public int Size, Wd, Ht; public short Planes, Bits; public int Comp, Img, Xp, Yp, Used, Imp, C0; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, EnumProc p, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsHungAppWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint f);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr SendMessageTimeoutW(IntPtr h, uint m, IntPtr w, StringBuilder l, uint f, uint ms, out IntPtr r);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int k);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint f, uint x, uint y, uint d, UIntPtr e);
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUT p);
    [DllImport("kernel32.dll")] static extern uint GetTickCount();
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr d);
    [DllImport("user32.dll")] static extern int FillRect(IntPtr d, ref RECT r, IntPtr b);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr d);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr d);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr d, IntPtr o);
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr o);
    [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr d, ref BMI b, uint u, out IntPtr bits, IntPtr s, uint o);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, uint op);
    [DllImport("gdi32.dll")] static extern bool GdiFlush();
    [DllImport("gdi32.dll")] static extern IntPtr CreateSolidBrush(int c);
    [DllImport("gdi32.dll")] static extern int SetTextColor(IntPtr d, int c);
    [DllImport("gdi32.dll")] static extern int SetBkMode(IntPtr d, int m);
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] static extern bool TextOutW(IntPtr d, int x, int y, string s, int n);
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] static extern bool GetTextExtentPoint32W(IntPtr d, string s, int n, out POINT z);
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr CreateFontW(int h, int w, int e, int o, int wt, uint i, uint u, uint s, uint cs, uint op, uint cp, uint q, uint pf, string face);
    [DllImport("gdi32.dll")] public static extern int GetDeviceCaps(IntPtr d, int i);
    [DllImport("dwmapi.dll")] static extern int DwmIsCompositionEnabled(out bool on);

    public static int Pid(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return (int)p; }
    public static string Text(IntPtr h) { StringBuilder s = new StringBuilder(260); GetWindowTextW(h, s, 260); return s.ToString().Trim(); }
    public static string Cls(IntPtr h) { StringBuilder s = new StringBuilder(100); GetClassNameW(h, s, 100); return s.ToString(); }
    public static Rectangle Rect(IntPtr h) { RECT r; return GetWindowRect(h, out r) ? r.Q : Rectangle.Empty; }
    public static List<IntPtr> Tops() { List<IntPtr> a = new List<IntPtr>(); EnumWindows(delegate(IntPtr h, IntPtr l) { a.Add(h); return true; }, IntPtr.Zero); return a; }
    public static List<IntPtr> Kids(IntPtr p) { List<IntPtr> a = new List<IntPtr>(); EnumChildWindows(p, delegate(IntPtr h, IntPtr l) { a.Add(h); return true; }, IntPtr.Zero); return a; }
    public static Point Cursor() { POINT p; GetCursorPos(out p); return new Point(p.X, p.Y); }
    public static Point ToClient(IntPtr h, Point s) { POINT p = new POINT(s.X, s.Y); ScreenToClient(h, ref p); return new Point(p.X, p.Y); }
    public static Point ToScreen(IntPtr h, Point c) { POINT p = new POINT(c.X, c.Y); ClientToScreen(h, ref p); return new Point(p.X, p.Y); }
    public static IntPtr At(Point s) { return WindowFromPoint(new POINT(s.X, s.Y)); }
    public static IntPtr Root(IntPtr h) { return GetAncestor(h, 2); }
    /* 마지막으로 화면을 만진 시각(윈도우 시계) · 그 뒤로 지난 시간 */
    public static uint LastInput() { LASTINPUT i = new LASTINPUT(); i.Size = 8; return GetLastInputInfo(ref i) ? i.Time : 0; }
    public static int IdleMs() { return unchecked((int)(GetTickCount() - LastInput())); }
    /* 창이 응답하는지 : 아무 일도 하지 않는 메시지(WM_NULL)에 대답하는지만 본다 */
    public static bool Alive(IntPtr h, uint ms) { IntPtr r; return !IsHungAppWindow(h) && SendMessageTimeoutW(h, 0, IntPtr.Zero, null, 3, ms, out r) != IntPtr.Zero; }
    /* 알림창 글자 : 다른 프로그램의 글자칸은 WM_GETTEXT 로 읽는다 */
    public static string TextOf(IntPtr h) { StringBuilder s = new StringBuilder(1000); IntPtr r; SendMessageTimeoutW(h, 13, new IntPtr(1000), s, 3, 500, out r); string t = s.ToString().Trim(); return t.Length > 0 ? t : Text(h); }
    public static void Press(IntPtr h) { PostMessageW(h, 0xF5, IntPtr.Zero, IntPtr.Zero); }                 // 단추 누르기 (BM_CLICK)
    public static void Mouse(IntPtr h, uint m, int w, Point c) { PostMessageW(h, m, new IntPtr(w), new IntPtr((c.Y << 16) | (c.X & 0xFFFF))); }
    public static void RealClick() { mouse_event(2, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(70); mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
    public static bool Composed() { try { bool on; return DwmIsCompositionEnabled(out on) == 0 && on; } catch { return false; } }
    public static string Screen_() { IntPtr d = GetDC(IntPtr.Zero); string s = GetDeviceCaps(d, 8) + "x" + GetDeviceCaps(d, 10) + "/" + GetDeviceCaps(d, 118) + "x" + GetDeviceCaps(d, 117) + "@" + GetDeviceCaps(d, 88); ReleaseDC(IntPtr.Zero, d); return s; }

    static BMI Bmi(int w, int h) { BMI b = new BMI(); b.Size = 40; b.Wd = w; b.Ht = -h; b.Planes = 1; b.Bits = 32; return b; }
    static Pix Copy(IntPtr src, int sx, int sy, int w, int h)
    {
        IntPtr m = CreateCompatibleDC(src), bits; BMI b = Bmi(w, h); IntPtr bm = CreateDIBSection(m, ref b, 0, out bits, IntPtr.Zero, 0);
        if (bm == IntPtr.Zero) { DeleteDC(m); return null; }
        IntPtr o = SelectObject(m, bm); bool ok = BitBlt(m, 0, 0, w, h, src, sx, sy, 0x00CC0020); GdiFlush();
        Pix p = null; if (ok) { p = new Pix(w, h); Marshal.Copy(bits, p.P, 0, w * h); for (int i = 0; i < p.P.Length; i++) p.P[i] &= 0xFFFFFF; }
        SelectObject(m, o); DeleteObject(bm); DeleteDC(m); return p;
    }
    /* 창 안쪽 그림. 창 자체에서 못 얻으면(한 가지 색뿐) 화면에서 그 자리를 찍는다 */
    public static Pix Grab(IntPtr h)
    {
        RECT c; if (!GetClientRect(h, out c) || c.R < 8 || c.B < 8 || c.R > 4000 || c.B > 3000) return null;
        IntPtr d = GetDC(h); Pix p = Copy(d, 0, 0, c.R, c.B); ReleaseDC(h, d);
        if (p != null && !p.Flat()) return p;
        Point s = ToScreen(h, Point.Empty); d = GetDC(IntPtr.Zero); p = Copy(d, s.X, s.Y, c.R, c.B); ReleaseDC(IntPtr.Zero, d); return p;
    }
    /* 글자를 흰 바탕에 그린 그림 : 화면 글자와 맞춰 보는 본 */
    public static Pix Draw(IntPtr font, string s, int rgb, out int adv)
    {
        IntPtr sc = GetDC(IntPtr.Zero), m = CreateCompatibleDC(sc), of = SelectObject(m, font); POINT z; GetTextExtentPoint32W(m, s, s.Length, out z); adv = z.X;
        int w = Math.Max(1, z.X), h = Math.Max(1, z.Y); IntPtr bits; BMI b = Bmi(w, h); IntPtr bm = CreateDIBSection(m, ref b, 0, out bits, IntPtr.Zero, 0), ob = SelectObject(m, bm);
        IntPtr br = CreateSolidBrush(0xFFFFFF); RECT r = new RECT(); r.R = w; r.B = h; FillRect(m, ref r, br); DeleteObject(br);
        SetBkMode(m, 1); SetTextColor(m, ((rgb & 255) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 255)); TextOutW(m, 0, 0, s, s.Length); GdiFlush();
        Pix p = new Pix(w, h); Marshal.Copy(bits, p.P, 0, w * h); for (int i = 0; i < p.P.Length; i++) p.P[i] &= 0xFFFFFF;
        SelectObject(m, ob); SelectObject(m, of); DeleteObject(bm); DeleteDC(m); ReleaseDC(IntPtr.Zero, sc); return p;
    }
}

/* ───────────── 그림 ───────────── */
sealed class Pix
{
    public readonly int Wd, Ht; public readonly int[] P;
    public Pix(int w, int h) { Wd = w; Ht = h; P = new int[w * h]; }
    public bool Same(Pix o) { if (o == null || o.Wd != Wd || o.Ht != Ht) return false; for (int i = 0; i < P.Length; i++) if (P[i] != o.P[i]) return false; return true; }
    public bool Flat() { for (int i = 1; i < P.Length; i++) if (P[i] != P[0]) return false; return true; }
    public static int Diff(int a, int b) { int r = Math.Abs(((a >> 16) & 255) - ((b >> 16) & 255)), g = Math.Abs(((a >> 8) & 255) - ((b >> 8) & 255)), c = Math.Abs((a & 255) - (b & 255)); return r > g ? (r > c ? r : c) : (g > c ? g : c); }
    public Pix Cut(Rectangle q) { q.Intersect(new Rectangle(0, 0, Wd, Ht)); if (q.Width < 1 || q.Height < 1) return null; Pix o = new Pix(q.Width, q.Height); for (int y = 0; y < q.Height; y++) Array.Copy(P, (q.Y + y) * Wd + q.X, o.P, y * q.Width, q.Width); return o; }
    /* 같은 크기의 그림이 얼마나 같은가 (0~100) */
    public int Like(Pix o) { if (o == null || o.Wd != Wd || o.Ht != Ht) return 0; int n = 0; for (int i = 0; i < P.Length; i++) if (Diff(P[i], o.P[i]) <= 24) n++; return n * 100 / P.Length; }
    public string Png()
    {
        using (Bitmap b = new Bitmap(Wd, Ht, PixelFormat.Format32bppRgb))
        {
            BitmapData d = b.LockBits(new Rectangle(0, 0, Wd, Ht), ImageLockMode.WriteOnly, PixelFormat.Format32bppRgb);
            for (int y = 0; y < Ht; y++) Marshal.Copy(P, y * Wd, new IntPtr(d.Scan0.ToInt64() + (long)y * d.Stride), Wd);
            b.UnlockBits(d); using (MemoryStream m = new MemoryStream()) { b.Save(m, ImageFormat.Png); return Convert.ToBase64String(m.ToArray()); }
        }
    }
    public string Raw() { byte[] b = new byte[8 + P.Length * 3]; BitConverter.GetBytes(Wd).CopyTo(b, 0); BitConverter.GetBytes(Ht).CopyTo(b, 4); for (int i = 0; i < P.Length; i++) { b[8 + i * 3] = (byte)(P[i] >> 16); b[9 + i * 3] = (byte)(P[i] >> 8); b[10 + i * 3] = (byte)P[i]; } return Convert.ToBase64String(b); }
    public static Pix FromRaw(string s) { try { byte[] b = Convert.FromBase64String(s); Pix p = new Pix(BitConverter.ToInt32(b, 0), BitConverter.ToInt32(b, 4)); for (int i = 0; i < p.P.Length; i++) p.P[i] = (b[8 + i * 3] << 16) | (b[9 + i * 3] << 8) | b[10 + i * 3]; return p; } catch { return null; } }
    /* 누른 점이 들어 있는 단추의 바탕 넓이. 흰 바탕(글자칸)이거나 단추 크기가 아니면 Empty */
    public Rectangle Face(int x, int y)
    {
        Dictionary<int, int> n = new Dictionary<int, int>(); int best = -1, sx = -1, sy = -1, c, dx, dy;
        for (dy = -8; dy <= 8; dy++) for (dx = -8; dx <= 8; dx++) { int a = x + dx, b = y + dy; if (a < 0 || b < 0 || a >= Wd || b >= Ht) continue; c = P[b * Wd + a]; n[c] = n.ContainsKey(c) ? n[c] + 1 : 1; if (best < 0 || n[c] > n[best]) { best = c; sx = a; sy = b; } }
        if (best < 0 || Diff(best, 0xFFFFFF) < 6) return Rectangle.Empty;
        bool[] seen = new bool[P.Length]; Queue<int> q = new Queue<int>(); q.Enqueue(sy * Wd + sx); seen[sy * Wd + sx] = true; int l = sx, r = sx, t = sy, m = sy; int[] st = { 1, -1, Wd, -Wd };
        while (q.Count > 0)
        {
            int i = q.Dequeue(), px = i % Wd, py = i / Wd; if (px < l) l = px; if (px > r) r = px; if (py < t) t = py; if (py > m) m = py; if (r - l > 240 || m - t > 110) return Rectangle.Empty;
            for (int k = 0; k < 4; k++) { int j = i + st[k]; if (j < 0 || j >= P.Length || seen[j] || (k < 2 && j / Wd != py)) continue; if (Diff(P[j], P[i]) <= 8 && Diff(P[j], best) <= 40) { seen[j] = true; q.Enqueue(j); } }
        }
        Rectangle f = Rectangle.FromLTRB(l, t, r + 1, m + 1); return f.Width >= 24 && f.Height >= 14 ? f : Rectangle.Empty;
    }
}

/* ───────────── 글자 읽기 : 같은 글꼴로 그려 본 그림과 한 점씩 맞춰 본다 ───────────── */
sealed class Cell { public int Adv, Ht; public int[] X, Y, C; }   // 비교할 점들 (진한 점 먼저)
sealed class Fnt
{
    public readonly string Face; public readonly int Px, Wt, Q; public int Ht; IntPtr h; readonly Dictionary<int, Cell> cells = new Dictionary<int, Cell>();
    public static int[] Colors = { 0x000000, 0xFF0000, 0x0000FF };
    /* 영문 이름 글꼴은 영문 글자표로 만든다 (한글 윈도우에서 다른 글꼴로 바뀌지 않게) */
    public Fnt(string f, int px, int wt, int q) { Face = f; Px = px; Wt = wt; Q = q; h = W.CreateFontW(-px, 0, 0, 0, wt, 0, 0, 0, (uint)(f.Length > 0 && f[0] < 128 ? 0 : 1), 0, 0, (uint)q, 0, f); Ht = Get('0', 0).Ht; }
    public void Free() { if (h != IntPtr.Zero) W.DeleteObject(h); h = IntPtr.Zero; }
    public Pix Shape(string s, out int adv) { return W.Draw(h, s, 0, out adv); }
    public override string ToString() { return Face + "|" + Px + "|" + Wt + "|" + Q; }
    public static Fnt Parse(string s) { try { string[] a = s.Split('|'); return new Fnt(a[0], int.Parse(a[1]), int.Parse(a[2]), int.Parse(a[3])); } catch { return null; } }
    public Cell Get(char ch, int col)
    {
        Cell c; int key = col * 65536 + ch; if (cells.TryGetValue(key, out c)) return c;
        int adv; Pix p = W.Draw(h, ch.ToString(), Colors[col], out adv); c = new Cell(); c.Adv = adv; c.Ht = p.Ht;
        /* 양 끝 한 줄은 옆 글자의 번짐이 섞이므로 비교하지 않는다 */
        int a = adv > 4 ? 1 : 0, b = adv > 4 ? adv - 1 : adv, n = 0; List<int> k = new List<int>(), v = new List<int>();
        for (int y = 0; y < p.Ht; y++) for (int x = a; x < b; x++) { v.Add(y * p.Wd + x); k.Add(-Pix.Diff(p.P[y * p.Wd + x], 0xFFFFFF)); }
        int[] ka = k.ToArray(), va = v.ToArray(); Array.Sort(ka, va); c.X = new int[va.Length]; c.Y = new int[va.Length]; c.C = new int[va.Length];
        foreach (int i in va) { c.X[n] = i % p.Wd; c.Y[n] = i / p.Wd; c.C[n++] = p.P[i]; }
        cells[key] = c; return c;
    }
    /* 검정·빨강·파랑 말고 다른 글자색이 쓰였으면 더한다 (8가지까지). 가로로 3점 이상 같은 색인 곳만 세어 글자 가장자리의 번짐은 뺀다 */
    public static void More(Pix g, Rectangle r)
    {
        r.Intersect(new Rectangle(1, 0, g.Wd - 2, g.Ht)); Dictionary<int, int> n = new Dictionary<int, int>(); int v;
        for (int y = r.Y; y < r.Bottom; y++) for (int x = r.X; x < r.Right; x++) { int i = y * g.Wd + x, c = g.P[i]; if (g.P[i - 1] == c && g.P[i + 1] == c && Pix.Diff(c, 0xFFFFFF) >= 128) n[c] = n.TryGetValue(c, out v) ? v + 1 : 1; }
        while (Colors.Length < 8)
        {
            int best = -1, bn = 7; foreach (KeyValuePair<int, int> k in n) { bool have = false; foreach (int c in Colors) if (Pix.Diff(c, k.Key) < 12) have = true; if (!have && k.Value > bn) { bn = k.Value; best = k.Key; } }
            if (best < 0) return; int[] a = new int[Colors.Length + 1]; Colors.CopyTo(a, 0); a[a.Length - 1] = best; Colors = a; L.og("글자색 추가 " + best.ToString("X6") + " " + bn);
        }
    }
    /* 그 자리에 그 글자가 있는가 : 뚜렷하게 다른 점이 하나도 없어야 한다 */
    public bool Is(Pix g, int x, int y, char ch, int col)
    {
        Cell c = Get(ch, col); if (x < 0 || y < 0 || x + c.Adv > g.Wd || y + c.Ht > g.Ht) return false; int soft = 0, lim = 3 + c.X.Length / 40;
        for (int i = 0; i < c.X.Length; i++) { int d = Pix.Diff(g.P[(y + c.Y[i]) * g.Wd + x + c.X[i]], c.C[i]); if (d > 48) return false; if (d > 20 && ++soft > lim) return false; }
        return true;
    }
    bool Blank(Pix g, int x, int y, int w) { if (x < 0 || x + w > g.Wd) return true; for (int j = 0; j < Ht; j++) for (int i = 0; i < w; i++) if (Pix.Diff(g.P[(y + j) * g.Wd + x + i], 0xFFFFFF) > 48) return false; return true; }
    /* 무늬대로 읽기 : d = 숫자, 그 밖에는 그 글자. 한 글자마다 좌우 한 점까지 밀린 것을 봐준다 */
    public string Read(Pix g, int x, int y, string pat, int col, out int end)
    {
        StringBuilder s = new StringBuilder(); end = x; bool first = true;
        foreach (char p in pat)
        {
            char hit = '\0'; int at = 0;
            for (int k = 0; k < (first ? 1 : 3) && hit == '\0'; k++) { int xx = x + (k == 0 ? 0 : k == 1 ? 1 : -1); if (p != 'd') { if (Is(g, xx, y, p, col)) { hit = p; at = xx; } } else for (char d = '0'; d <= '9'; d++) if (Is(g, xx, y, d, col)) { hit = d; at = xx; break; } }
            if (hit == '\0') return null; first = false; s.Append(hit); x = at + Get(hit, col).Adv; end = x;
        }
        return s.ToString();
    }
    /* 낱말 찾기 : 앞뒤가 비어 있는 그 글자 그대로 */
    public List<Point> Find(Pix g, Rectangle r, string word)
    {
        List<Point> o = new List<Point>(); if (word.Length == 0) return o; r.Intersect(new Rectangle(0, 0, g.Wd, g.Ht)); int end;
        for (int col = 0; col < Colors.Length; col++) { Cell c = Get(word[0], col); if (c.X.Length == 0) continue; int ax = c.X[0], ay = c.Y[0], ac = c.C[0]; for (int y = r.Y; y + Ht <= r.Bottom; y++) for (int x = r.X; x + c.Adv <= r.Right; x++) if (Pix.Diff(g.P[(y + ay) * g.Wd + x + ax], ac) <= 48 && Is(g, x, y, word[0], col) && Read(g, x, y, word, col, out end) != null && Blank(g, x - 3, y, 2) && Blank(g, end + 1, y, 2)) o.Add(new Point(x, y)); }
        return o;
    }
    /* 입고번호 찾기 : 2 로 시작하는 10~12자리 숫자 */
    public List<Num> Nums(Pix g, Rectangle r)
    {
        List<Num> o = new List<Num>(); r.Intersect(new Rectangle(0, 0, g.Wd, g.Ht)); int end, e2;
        for (int col = 0; col < Colors.Length; col++)
        {
            Cell c = Get('2', col); int ax = c.X[0], ay = c.Y[0], ac = c.C[0];
            for (int y = r.Y; y + Ht <= r.Bottom; y++) for (int x = r.X; x + c.Adv * 10 <= r.Right; x++)
                {
                    if (Pix.Diff(g.P[(y + ay) * g.Wd + x + ax], ac) > 48 || !Is(g, x, y, '2', col) || !Blank(g, x - 3, y, 2)) continue;
                    string s = Read(g, x, y, "dddddddddd", col, out end), t; if (s == null) continue;
                    while (s.Length < 14 && (t = Read(g, end, y, "d", col, out e2)) != null) { s += t; end = e2; }
                    if (s.Length <= 12 && Blank(g, end + 1, y, 2)) { Num n = new Num(); n.S = s; n.X = x; n.Y = y; n.H = Ht; o.Add(n); x = end; }
                }
        }
        o.Sort(delegate(Num a, Num b) { return a.Y != b.Y ? a.Y - b.Y : a.X - b.X; }); return o;
    }
    /* 장착일자 찾기 : 2026-12-29 14:43:36 */
    public string Date(Pix g, Rectangle r)
    {
        r.Intersect(new Rectangle(0, 0, g.Wd, g.Ht)); int end;
        for (int col = 0; col < Colors.Length; col++) { Cell c = Get('2', col); int ax = c.X[0], ay = c.Y[0], ac = c.C[0]; for (int y = r.Y; y + Ht <= r.Bottom; y++) for (int x = r.X; x + c.Adv * 12 <= r.Right; x++) { if (Pix.Diff(g.P[(y + ay) * g.Wd + x + ax], ac) > 48 || !Is(g, x, y, '2', col)) continue; string s = Read(g, x, y, "dddd-dd-dd dd:dd:dd", col, out end); if (s != null) return s; } }
        return null;
    }
    static readonly string[] Faces = { "Tahoma", "맑은 고딕", "굴림", "돋움", "Arial", "Segoe UI", "Verdana", "MS Sans Serif", "Microsoft Sans Serif", "굴림체", "돋움체", "나눔고딕", "NanumGothic", "바탕", "Consolas", "Courier New" };
    /* 화면에 쓰인 글꼴 알아내기 : date=false 면 입고번호, true 면 장착일자가 읽히는 글꼴. until 시각까지만 찾는다 */
    public static Fnt Detect(Pix g, Rectangle r, bool date, Fnt known, long until)
    {
        if (known != null && (date ? known.Date(g, r) != null : known.Nums(g, r).Count > 0)) return known;
        int[] qs = { 0, 5, 4, 3 }, px = { 15, 14, 13, 16, 12, 17, 18, 11, 19, 20, 21, 22, 24 };
        foreach (int q in qs) foreach (string f in Faces) foreach (int p in px) foreach (int w in new int[] { 400, 700 })
                    { if (P.T > until) return null; Fnt t = new Fnt(f, p, w, q); if (date ? t.Date(g, r) != null : t.Nums(g, r).Count > 0) return t; t.Free(); }
        return null;
    }
}
struct Num { public string S; public int X, Y, H; }

/* ───────────── 설정 · 기록 · 서버 ───────────── */
struct Raw { public string S; public Raw(string s) { S = s; } }
static class J
{
    public static string S(string s) { if (s == null) return "null"; StringBuilder b = new StringBuilder("\""); foreach (char c in s) { if (c == '"' || c == '\\') b.Append('\\').Append(c); else if (c < 32) b.Append("\\u").Append(((int)c).ToString("x4")); else b.Append(c); } return b.Append('"').ToString(); }
    public static string V(object o)
    {
        if (o == null) return "null"; if (o is Raw) return ((Raw)o).S; if (o is string) return S((string)o); if (o is bool) return (bool)o ? "true" : "false";
        if (o is Rectangle) { Rectangle r = (Rectangle)o; return "[" + r.X + "," + r.Y + "," + r.Width + "," + r.Height + "]"; }
        if (o is System.Collections.IEnumerable) { List<string> a = new List<string>(); foreach (object x in (System.Collections.IEnumerable)o) a.Add(V(x)); return "[" + string.Join(",", a.ToArray()) + "]"; }
        return Convert.ToString(o, CultureInfo.InvariantCulture);
    }
    public static Raw O(params object[] kv) { List<string> a = new List<string>(); for (int i = 0; i + 1 < kv.Length; i += 2) a.Add(S((string)kv[i]) + ":" + V(kv[i + 1])); return new Raw("{" + string.Join(",", a.ToArray()) + "}"); }
    /* 서버 응답 읽기 (사전 · 목록 · 글자 · 수 · 참거짓) */
    public static object Parse(string s) { int i = 0; return Val(s, ref i); }
    static void Ws(string s, ref int i) { while (i < s.Length && s[i] <= ' ') i++; }
    static object Val(string s, ref int i)
    {
        Ws(s, ref i); if (i >= s.Length) return null; char c = s[i];
        if (c == '{') { Dictionary<string, object> d = new Dictionary<string, object>(); i++; for (Ws(s, ref i); s[i] != '}'; Ws(s, ref i)) { if (s[i] == ',') { i++; continue; } string k = (string)Val(s, ref i); Ws(s, ref i); i++; d[k] = Val(s, ref i); } i++; return d; }
        if (c == '[') { List<object> a = new List<object>(); i++; for (Ws(s, ref i); s[i] != ']'; Ws(s, ref i)) { if (s[i] == ',') { i++; continue; } a.Add(Val(s, ref i)); } i++; return a; }
        if (c == '"') { StringBuilder b = new StringBuilder(); for (i++; s[i] != '"'; i++) { if (s[i] != '\\') { b.Append(s[i]); continue; } char e = s[++i]; if (e == 'u') { b.Append((char)int.Parse(s.Substring(i + 1, 4), NumberStyles.HexNumber)); i += 4; } else b.Append(e == 'n' ? '\n' : e == 't' ? '\t' : e == 'r' ? '\r' : e); } i++; return b.ToString(); }
        int st = i; while (i < s.Length && ",]} \r\n\t".IndexOf(s[i]) < 0) i++; string w = s.Substring(st, i - st);
        if (w == "null") return null; if (w == "true") return true; if (w == "false") return false; return double.Parse(w, CultureInfo.InvariantCulture);
    }
    public static object G(object d, string k) { Dictionary<string, object> m = d as Dictionary<string, object>; object v; return m != null && m.TryGetValue(k, out v) ? v : null; }
}
/* 글자 파일 한 장에 이름=값 으로 저장 */
sealed class Kv
{
    readonly string path; readonly Dictionary<string, string> v = new Dictionary<string, string>();
    public Kv(string p) { path = p; try { if (File.Exists(p)) foreach (string l in File.ReadAllLines(p, Encoding.UTF8)) { int i = l.IndexOf('='); if (i > 0) v[l.Substring(0, i)] = l.Substring(i + 1).Replace("\\n", "\n"); } } catch { } }
    public string this[string k] { get { string s; return v.TryGetValue(k, out s) ? s : ""; } set { v[k] = value ?? ""; } }
    public int Int(string k) { int n; return int.TryParse(this[k], out n) ? n : 0; }
    public void Save() { List<string> a = new List<string>(); foreach (KeyValuePair<string, string> x in v) a.Add(x.Key + "=" + x.Value.Replace("\r", "").Replace("\n", "\\n")); File.WriteAllLines(path + ".new", a.ToArray(), new UTF8Encoding(false)); if (File.Exists(path)) File.Delete(path); File.Move(path + ".new", path); }
}
static class L
{
    static readonly object k = new object();
    public static void og(string s) { try { lock (k) { string p = Path.Combine(P.Dir, "log.txt"); FileInfo f = new FileInfo(p); if (f.Exists && f.Length > 1000000) { File.Delete(p + ".old"); File.Move(p, p + ".old"); } File.AppendAllText(p, DateTime.Now.ToString("MM-dd HH:mm:ss.fff ") + s + "\r\n", Encoding.UTF8); } } catch { } }
}
sealed class Job { public long Id; public string No, Lot, St; public double Kg; public DateTime At; public bool Dup; }
static class Net
{
    public static volatile string Mode = "off"; public static volatile bool Up; public static volatile int Secs = 10; public static volatile Job Cur; public static string Way = "", Err = "";
    static readonly Dictionary<long, string[]> done = new Dictionary<long, string[]>();   // 서버에 아직 못 알린 처리 결과
    static readonly AutoResetEvent wake = new AutoResetEvent(false); static int way = -1;
    static string Http(string url, string body)
    {
        HttpWebRequest r = (HttpWebRequest)WebRequest.Create(url); r.Method = "POST"; r.Timeout = r.ReadWriteTimeout = 12000; r.ContentType = "application/json"; r.UserAgent = "kiosk-input/" + P.VER; r.Headers["apikey"] = P.KEY; r.Headers["Authorization"] = "Bearer " + P.KEY; r.ServicePoint.Expect100Continue = false;
        byte[] b = Encoding.UTF8.GetBytes(body); r.ContentLength = b.Length; using (Stream s = r.GetRequestStream()) s.Write(b, 0, b.Length);
        using (WebResponse p = r.GetResponse()) using (StreamReader t = new StreamReader(p.GetResponseStream(), Encoding.UTF8)) return t.ReadToEnd();
    }
    /* 예전 윈도우에서 .NET 이 새 보안 연결(TLS 1.2)을 못 할 때 : 윈도우의 다른 통신 부품으로 보낸다 */
    static string Com(string id, string url, string body)
    {
        Type t = Type.GetTypeFromProgID(id); if (t == null) throw new Exception(id + " 없음"); object o = Activator.CreateInstance(t); System.Reflection.BindingFlags f = System.Reflection.BindingFlags.InvokeMethod, g = System.Reflection.BindingFlags.GetProperty;
        t.InvokeMember("Open", f, null, o, new object[] { "POST", url, false }); if (id[0] == 'W') { try { t.InvokeMember("Option", System.Reflection.BindingFlags.SetProperty, null, o, new object[] { 9, 2048 }); } catch { } t.InvokeMember("SetTimeouts", f, null, o, new object[] { 12000, 12000, 12000, 12000 }); }
        foreach (string[] h in new string[][] { new string[] { "Content-Type", "application/json" }, new string[] { "apikey", P.KEY }, new string[] { "Authorization", "Bearer " + P.KEY } }) t.InvokeMember("SetRequestHeader", f, null, o, new object[] { h[0], h[1] });
        t.InvokeMember("Send", f, null, o, new object[] { body }); int st = Convert.ToInt32(t.InvokeMember("Status", g, null, o, null)); string x = Convert.ToString(t.InvokeMember("ResponseText", g, null, o, null)); if (st >= 300) throw new Exception("HTTP " + st + " " + x); return x;
    }
    static readonly object one = new object();
    public static string Rpc(string fn, string body)
    {
        string url = P.Url + fn, err = ""; int first = way < 0 ? 0 : way;
        lock (one)
        {
            for (int n = 0; n < (way < 0 ? 3 : 1); n++)
            {
                int w = first + n;
                try { string r = w == 0 ? Http(url, body) : Com(w == 1 ? "WinHttp.WinHttpRequest.5.1" : "MSXML2.XMLHTTP", url, body); way = w; Way = w == 0 ? "net" : w == 1 ? "winhttp" : "xmlhttp"; Up = true; Err = ""; return r; }
                catch (WebException e) { HttpWebResponse p = e.Response as HttpWebResponse; if (p != null) { int c = (int)p.StatusCode; p.Close(); way = w; Up = c < 500; Err = "HTTP " + c; throw new Exception("HTTP " + c); } err += " / " + e.Status + " " + e.Message; }
                catch (Exception e) { err += " / " + (e.InnerException ?? e).Message; }
            }
            Up = false; Err = err.Trim(' ', '/'); throw new Exception(Err);
        }
    }
    static readonly DateTime Ep = new DateTime(1970, 1, 1);
    static void Poll()
    {
        object o = J.Parse(Rpc("kiosk_poll", J.O("p_machine", P.Mc, "p_ver", P.VER, "p_ready", Prof.Now.Ready, "p_state", Ui.State).S)); string m = J.G(o, "mode") as string ?? "off"; if (m != Mode) L.og("설정 " + Mode + " → " + m); Mode = m; object r = J.G(o, "row"), t = J.G(o, "now"), ev = J.G(o, "every"); Secs = ev is double ? (int)Math.Max(5, Math.Min(600, (double)ev)) : 10; if (t is double) P.Shift = ((double)t) - (DateTime.UtcNow - Ep).TotalSeconds; Job j = null;
        if (r != null) { j = new Job(); j.Id = Convert.ToInt64(J.G(r, "id")); j.No = J.G(r, "receipt_no") as string ?? ""; j.Lot = J.G(r, "heat_no") as string ?? ""; j.St = J.G(r, "status") as string; j.Kg = Convert.ToDouble(J.G(r, "kg") ?? 0.0); j.At = Ep.AddSeconds(Convert.ToDouble(J.G(r, "at"))).AddHours(9); j.Dup = true.Equals(J.G(r, "dup")); lock (done) if (done.ContainsKey(j.Id)) j = null; }
        Job c = Cur; if (j != null && (c == null || c.Id != j.Id)) L.og("새 대기 #" + j.Id + " " + j.No + " " + j.Lot); if (j == null || c == null || c.Id != j.Id || c.St != j.St) Cur = j;
    }
    /* 처리 상태 저장. 결과(final)는 서버가 받을 때까지 되풀이한다 */
    public static bool Result(long id, string st, string msg, bool final)
    {
        if (final) lock (done) done[id] = new string[] { st, msg };
        try { bool ok = Rpc("kiosk_result", J.O("p_machine", P.Mc, "p_id", id, "p_status", st, "p_msg", msg).S).Trim() == "true"; if (final) { lock (done) done.Remove(id); if (Cur != null && Cur.Id == id) Cur = null; } return ok; }
        catch (Exception e) { L.og("결과 저장 실패 #" + id + " " + st + " " + e.Message); if (final) Cur = null; return false; }
    }
    /* 화면 기록 올리기 : 파일로 남겨 두고 보내지면 지운다 (서버 연결이 끊겨도 남는다) */
    public static void Report(string kind, long id, Raw data, List<KeyValuePair<string, Pix>> imgs)
    {
        try
        {
            List<object> a = new List<object>(); if (imgs != null) foreach (KeyValuePair<string, Pix> x in imgs) if (x.Value != null) a.Add(J.O("n", x.Key, "b", x.Value.Png()));
            string d = Path.Combine(P.Dir, "out"); Directory.CreateDirectory(d); string[] f = Directory.GetFiles(d, "*.json"); Array.Sort(f); for (int i = 0; i + 40 <= f.Length; i++) File.Delete(f[i]);
            string p = Path.Combine(d, DateTime.Now.ToString("yyyyMMddHHmmssfff") + "_" + kind); File.WriteAllText(p + ".tmp", J.O("p_machine", P.Mc, "p_ver", P.VER, "p_kind", kind, "p_input", id > 0 ? (object)id : null, "p_data", data, "p_imgs", a).S, new UTF8Encoding(false)); File.Move(p + ".tmp", p + ".json"); wake.Set();
        }
        catch (Exception e) { L.og("기록 저장 실패 " + e.Message); }
    }
    static void Flush()
    {
        KeyValuePair<long, string[]>[] w; lock (done) { w = new KeyValuePair<long, string[]>[done.Count]; int i = 0; foreach (KeyValuePair<long, string[]> x in done) w[i++] = x; } foreach (KeyValuePair<long, string[]> x in w) if (!Result(x.Key, x.Value[0], x.Value[1], true) && !Up) return;
        string d = Path.Combine(P.Dir, "out"); if (!Directory.Exists(d)) return; string[] f = Directory.GetFiles(d, "*.json"); Array.Sort(f);
        foreach (string p in f) { try { Rpc("kiosk_report", File.ReadAllText(p, Encoding.UTF8)); } catch (Exception e) { L.og("기록 올리기 실패 " + e.Message); if (!e.Message.StartsWith("HTTP 4")) return; } File.Delete(p); }
    }
    public static void Wake() { wake.Set(); }
    public static void Loop()
    {
        while (!P.Stop)
        {
            try { Poll(); Flush(); } catch (Exception e) { L.og("서버 " + e.Message); }
            wake.WaitOne(!Up ? 20000 : P.Every, false);
        }
    }
}
/* ───────────── PIMMES 창 찾기 ───────────── */
sealed class Kid
{
    public IntPtr H; public string C, T; public int Id; public Rectangle R;
    public static bool IsBtn(string c) { return c.IndexOf("button", StringComparison.OrdinalIgnoreCase) >= 0; }
    public bool Btn { get { return IsBtn(C); } }
}
static class Pim
{
    public static IntPtr Main; public static int Pid; public static bool Sure;   // Sure: 단추 이름으로 찾았다
    static readonly string[] Sig = { "불량입력", "작업완료", "작업지시서", "작업문서", "관리자호출" };
    const string Known = "|조회|이전행|다음행|페이지업|페이지다운|데이터선택|나가기|원소재|작업자|작업문서|작업완료|불량입력|관리자|확인|취소|아니오|닫기|저장|삭제|입력|시작|종료|추가|수정|선택|출력|인쇄|비가동|";
    public static string N(string s) { return s.Replace(" ", "").Replace("\r", "").Replace("\n", "").Replace("&", ""); }
    /* 번호가 든 낱말을 # 으로 바꾼 글 : 같은 창·같은 물음인지 비교할 때 */
    public static string Num(string s) { return System.Text.RegularExpressions.Regex.Replace(System.Text.RegularExpressions.Regex.Replace(s, @"[A-Za-z0-9_\-\./:,()]*\d[A-Za-z0-9_\-\./:,()]*", "#"), @"\s+", " ").Trim(); }
    /* 창 안의 단추·칸 배치 (좌표는 그 창 안쪽 기준) */
    public static List<Kid> Layout(IntPtr w)
    {
        List<Kid> a = new List<Kid>(); Point o = W.ToScreen(w, Point.Empty);
        foreach (IntPtr h in W.Kids(w))
        {
            if (!W.IsWindowVisible(h)) continue; Kid k = new Kid(); k.H = h; k.C = W.Cls(h); k.T = W.Text(h); k.Id = W.GetDlgCtrlID(h); k.R = W.Rect(h); k.R.Offset(-o.X, -o.Y);
            if (k.T.Length == 0 && k.Btn && !W.IsHungAppWindow(w)) k.T = W.TextOf(h); a.Add(k);
        }
        return a;
    }
    public static string Btns(List<Kid> l) { List<string> a = new List<string>(); foreach (Kid k in l) if (k.Btn) a.Add(N(k.T)); return string.Join("|", a.ToArray()); }
    /* 창 안의 고정 제목(한글 3자 이상) : 같은 틀로 만든 다른 창과 구별할 때 */
    public static string Labels(List<Kid> l) { List<string> a = new List<string>(); foreach (Kid k in l) if (!k.Btn && System.Text.RegularExpressions.Regex.IsMatch(k.T, "[가-힣].*[가-힣].*[가-힣]")) a.Add(Num(k.T).Replace("|", " ")); return string.Join("|", a.ToArray()); }
    /* want 의 이름 가운데 have 에도 있는 것이 pct % 이상인가 */
    public static bool Most(string want, string have, int pct) { if (want.Length == 0) return true; string[] a = want.Split('|'); int n = 0; foreach (string x in a) if (("|" + have + "|").Contains("|" + x + "|")) n++; return n * 100 >= a.Length * pct; }
    public static Kid Btn(List<Kid> l, string t) { if (t.Length > 0) foreach (Kid k in l) if (k.Btn && N(k.T) == t) return k; return null; }
    /* 기록에 남기는 이름 : 사람 이름일 수 있는 짧은 한글은 글자 수만, 단추가 아닌 칸도 글자 수만 */
    public static string Safe(Kid k) { string t = N(k.T); if (t.Length == 0) return ""; return k.Btn && (Known.Contains("|" + t + "|") || !System.Text.RegularExpressions.Regex.IsMatch(t, "^[가-힣]{2,4}$")) ? k.T : "(글자 " + t.Length + ")"; }
    public static List<object> Json(List<Kid> l) { List<object> a = new List<object>(); foreach (Kid k in l) if (a.Count < 120) a.Add(J.O("c", k.C, "id", k.Id, "r", k.R, "t", Safe(k))); return a; }

    /* 단추 이름으로 키오스크 화면을 찾는다. 이름이 없으면 파워빌더 큰 창(로그인 창일 수도 있어 계속 다시 찾아본다) */
    public static bool Find()
    {
        IntPtr alt = IntPtr.Zero; Rectangle sc = Screen.PrimaryScreen.Bounds; int me = Process.GetCurrentProcess().Id; IntPtr was = Main; Main = IntPtr.Zero; Sure = false;
        foreach (IntPtr w in W.Tops())
        {
            if (!W.IsWindowVisible(w) || W.Pid(w) == me) continue; Rectangle r = W.Rect(w); if (!W.IsIconic(w) && (r.Width < 600 || r.Height < 400)) continue;
            int n = 0; foreach (IntPtr h in W.Kids(w)) if (Array.IndexOf(Sig, N(W.Text(h))) >= 0) n++;
            if (n >= 3) { Main = w; Sure = true; break; } if (alt == IntPtr.Zero && W.Cls(w).StartsWith("FNWND") && r.Width * r.Height * 10 >= sc.Width * sc.Height * 6) alt = w;
        }
        if (Main == IntPtr.Zero) Main = alt; if (Main == IntPtr.Zero) return false;
        Pid = W.Pid(Main); if (Main != was) L.og("MES 창 찾음 " + W.Cls(Main) + (Opener() == null ? " (원소재 단추는 아직 모름)" : "")); return true;
    }
    /* [원소재 투입]을 여는 자리 : 사람이 눌렀던 자리, 없으면 이름으로 */
    public static Spot Opener()
    {
        if (Prof.Now.Go != null && Prof.Now.Go.Find(Main) != IntPtr.Zero) return Prof.Now.Go;
        Kid b = null; foreach (Kid k in Layout(Main)) if (k.Btn && N(k.T).StartsWith("원소재") && (b == null || N(k.T) == "원소재투입" || (N(k.T) == "원소재" && N(b.T) != "원소재투입"))) b = k;
        return b == null ? null : Spot.Of(b, new Point(b.R.X + b.R.Width / 2, b.R.Y + b.R.Height / 2), null);
    }
    public static bool Ok() { return Main != IntPtr.Zero && W.IsWindow(Main) && W.IsWindowVisible(Main); }
    public static bool Hung() { return W.IsHungAppWindow(Main); }
    /* PIMMES 가 띄운 다른 창들 (위에 있는 것부터) */
    public static List<IntPtr> Others() { List<IntPtr> a = new List<IntPtr>(); foreach (IntPtr h in W.Tops()) if (h != Main && W.Pid(h) == Pid && W.IsWindowVisible(h)) { Rectangle r = W.Rect(h); if (r.Width > 60 && r.Height > 40) a.Add(h); } return a; }
    /* 화면 글자에서 호기 이름 찾기 : 01_200 또는 01호기(200톤) */
    public static string Machine() { if (Main == IntPtr.Zero) return ""; List<IntPtr> a = W.Kids(Main); a.Insert(0, Main); foreach (IntPtr h in a) { System.Text.RegularExpressions.Match m = System.Text.RegularExpressions.Regex.Match(W.Text(h), @"(?<!\d)(\d\d)(?:_|호기 ?\()(\d{2,3})(?!\d)"); if (m.Success) foreach (string x in P.MC) if (x.EndsWith("|" + m.Groups[1].Value + "|" + int.Parse(m.Groups[2].Value))) return x; } return ""; }
}

/* 사람이 누른 자리 : 그 자리의 칸(종류·이름·위치)과 누른 점, 단추가 아니면 그 둘레 그림 */
sealed class Spot
{
    public string C = "", T = ""; public Rectangle R; public Point At; public Pix Face;   // At 은 창 안쪽 좌표
    static Rectangle Near(Point c) { return new Rectangle(c.X - 24, c.Y - 14, 48, 28); }
    public static Spot Of(Kid k, Point c, Pix g) { Spot o = new Spot(); o.At = c; if (k != null) { o.C = k.C; o.R = k.R; if (k.Btn) o.T = Pim.N(k.T); } if (o.T.Length == 0 && g != null) o.Face = g.Cut(Near(c)); return o; }
    public static Spot On(List<Kid> l, Point c, Pix g) { Kid b = null; foreach (Kid k in l) if (k.R.Contains(c) && (b == null || k.R.Width * k.R.Height < b.R.Width * b.R.Height)) b = k; return Of(b, c, g); }
    /* 그 창에서 같은 칸을 찾는다. 이름 있는 단추는 이름으로, 나머지는 종류와 자리로 */
    public IntPtr Find(IntPtr w)
    {
        if (C.Length == 0) return w; List<Kid> l = Pim.Layout(w); if (T.Length > 0) { Kid b = Pim.Btn(l, T); return b == null ? IntPtr.Zero : b.H; }
        foreach (Kid k in l) if (k.C == C && Math.Abs(k.R.X - R.X) < 3 && Math.Abs(k.R.Y - R.Y) < 3 && Math.Abs(k.R.Width - R.Width) < 3 && Math.Abs(k.R.Height - R.Height) < 3) return k.H; return IntPtr.Zero;
    }
    /* 이름 없는 자리는 그 둘레 그림이 그때와 같아야 누른다 */
    public bool Looks(IntPtr w) { if (T.Length > 0) return true; if (Face == null) return Kid.IsBtn(C); Pix g = W.Grab(w), f = g == null ? null : g.Cut(Near(At)); return f != null && f.Like(Face) >= 80; }
    public string Say { get { return C + "|" + T + "|" + J.V(R) + "|" + At.X + "," + At.Y; } }
    public void Save(Kv k, string n) { k[n] = C + "\t" + T + "\t" + Prof.Rs(R) + "\t" + At.X + "\t" + At.Y; k[n + "face"] = Face == null ? "" : Face.Raw(); }
    public static Spot Load(Kv k, string n) { string[] a = k[n].Split('\t'); if (a.Length != 5) return null; Spot o = new Spot(); o.C = a[0]; o.T = a[1]; o.R = Prof.Rp(a[2]); o.At = new Point(int.Parse(a[3]), int.Parse(a[4])); o.Face = Pix.FromRaw(k[n + "face"]); return o; }
}

/* ───────────── 사람이 한 번 누른 것을 보고 익힌 내용 ───────────── */
sealed class Prof
{
    public static Prof Now = new Prof(null);
    public bool Ready, Closes, Line; public Spot Go, Out; public string PC = "", PT = "", PB = "", PL = "", LC = "", TC = ""; public int PW, PH, Dx, Dy, Bw, Bh, Ry; public Rectangle LR, TR; public Fnt F, TF; public Pix Patch;
    public List<string[]> D = new List<string[]>();   // 알림창 모양, 누른 단추, 단추 번호
    public static Rectangle Rp(string s) { string[] a = s.Split(','); return a.Length == 4 ? new Rectangle(int.Parse(a[0]), int.Parse(a[1]), int.Parse(a[2]), int.Parse(a[3])) : Rectangle.Empty; }
    public static string Rs(Rectangle r) { return r.X + "," + r.Y + "," + r.Width + "," + r.Height; }
    public Prof(Kv k)
    {
        if (k == null || k["ver"] != "2") return; Go = Spot.Load(k, "go"); Out = Spot.Load(k, "out"); PC = k["popcls"]; PT = k["poptitle"]; PB = k["popbtn"]; PL = k["poplabel"]; PW = k.Int("popw"); PH = k.Int("poph"); LC = k["listcls"]; LR = Rp(k["list"]); TC = k["topcls"]; TR = Rp(k["top"]);
        F = Fnt.Parse(k["font"]); TF = Fnt.Parse(k["topfont"]); Dx = k.Int("dx"); Dy = k.Int("dy"); Bw = k.Int("bw"); Bh = k.Int("bh"); Ry = k.Int("ry"); Patch = Pix.FromRaw(k["patch"]); Closes = k["closes"] == "1"; Line = k["line"] == "1";
        for (int i = 0; i < k.Int("dlg"); i++) D.Add(k["dlg" + i].Split('\t')); Ready = k["ready"] == "1" && F != null && Patch != null && Line;
    }
    public void Save(Kv k)
    {
        k["ver"] = "2"; k["ready"] = Ready ? "1" : "0"; if (Go != null) Go.Save(k, "go"); if (Out != null) Out.Save(k, "out"); k["popcls"] = PC; k["poptitle"] = PT; k["popbtn"] = PB; k["poplabel"] = PL; k["popw"] = "" + PW; k["poph"] = "" + PH; k["listcls"] = LC; k["list"] = Rs(LR); k["topcls"] = TC; k["top"] = Rs(TR); k["font"] = "" + F; k["topfont"] = "" + TF;
        k["dx"] = "" + Dx; k["dy"] = "" + Dy; k["bw"] = "" + Bw; k["bh"] = "" + Bh; k["ry"] = "" + Ry; k["patch"] = Patch == null ? "" : Patch.Raw(); k["closes"] = Closes ? "1" : "0"; k["line"] = Line ? "1" : "0"; k["dlg"] = "" + D.Count; for (int i = 0; i < D.Count; i++) k["dlg" + i] = string.Join("\t", D[i]); k.Save();
    }
    /* 원소재 투입 창이 맞는가 : 창 종류·크기·제목과 목록 칸이 익힌 것과 같고, 단추 이름과 창 안의 제목이 대부분 같다 (같은 틀로 만든 다른 창과 헷갈리지 않게) */
    public bool Is(string cls, Rectangle r, string title, List<Kid> l)
    {
        return PC.Length > 0 && cls == PC && Math.Abs(r.Width - PW) <= 4 && Math.Abs(r.Height - PH) <= 4 && Pim.Num(title) == PT && List(l) != null && Pim.Most(PB, Pim.Btns(l), 70) && Pim.Most(PL, Pim.Labels(l), 50);
    }
    public bool IsPop(IntPtr w) { return PC.Length > 0 && W.Cls(w) == PC && Is(PC, W.Rect(w), W.Text(w), Pim.Layout(w)); }
    /* 재고 목록 칸 */
    public Kid List(List<Kid> l) { string c = LC.Split('|')[0]; foreach (Kid k in l) if (!k.Btn && k.C == c && k.R == LR) return k; return null; }
}

/* ───────────── 알림창 ───────────── */
sealed class Dlg
{
    public IntPtr H; public long T0, T1; public string C = "", Title = "", Text = "", Hit; public int HitId; public List<Kid> B = new List<Kid>(); public Pix Img; public Rectangle R; public Point Cur; public bool Edit;
    public Dlg(IntPtr h)
    {
        H = h; T0 = P.T; Cur = W.Cursor(); R = W.Rect(h); C = W.Cls(h); Title = W.Text(h); Img = W.Grab(h);
        foreach (Kid k in Pim.Layout(h)) { if (k.Btn) { k.T = W.TextOf(k.H); k.R = W.Rect(k.H); B.Add(k); } else if (k.C.IndexOf("edit", StringComparison.OrdinalIgnoreCase) >= 0) Edit = true; else { string t = W.TextOf(k.H); if (t.Length > Text.Length) Text = t; } }
    }
    public string Sig { get { List<string> a = new List<string>(); foreach (Kid k in B) a.Add(Pim.N(k.T)); return (C + "/" + Title + "/" + Pim.Num(Text) + "/" + string.Join("|", a.ToArray())).Replace("\t", " ").Replace("\n", " "); } }
    /* 이 코일에 대한 물음인가 : 번호가 하나도 없거나, 있으면 이 코일의 번호가 들어 있다 (잔량 등 다른 수를 묻는 창은 사람에게 맡긴다) */
    public bool About(Job j) { if (Pim.Num(Text).IndexOf('#') < 0) return true; foreach (string x in Text.Split(new char[] { ' ', '\n', '\r', '\t', '[', ']', '\'', '"', '(', ')', ',', ':' }, StringSplitOptions.RemoveEmptyEntries)) if (x == j.No || (x == j.Lot && x.Length > 0)) return true; return false; }
    public string Say { get { string s = System.Text.RegularExpressions.Regex.Replace(Text.Length > 0 ? Text : Title, @"\s+", " ").Trim(); return s.Length > 120 ? s.Substring(0, 120) : s; } }
    public Raw Json() { List<object> a = new List<object>(); foreach (Kid k in B) a.Add(J.O("t", k.T, "id", k.Id)); return J.O("cls", C, "title", Title, "text", Text, "btns", a, "hit", Hit, "edit", Edit, "ms", T1 > 0 ? T1 - T0 : -1); }
    public void Press(Kid k) { if (C == "#32770") W.PostMessageW(H, 0x111, new IntPtr(k.Id), k.H); else W.Press(k.H); }
}

/* ───────────── 사람이 누르는 동안 보기 ───────────── */
sealed class Tap { public long T; public Point S; }
sealed class Shot { public long T; public Pix P; }
static class Rec
{
    static readonly List<Tap> taps = new List<Tap>(); static readonly Dictionary<string, int> skip = new Dictionary<string, int>(); static int looks, lost; static DateTime day; static long moved, lastTap, want;
    public static string HandNo = ""; public static bool HandSure; public static DateTime HandAt = DateTime.MinValue; static Fnt F, TF;   // 마지막으로 사람이 직접 누른 입고번호·시각, 투입된 것까지 봤는지
    /* 누름 살피기 : 누른 순간의 자리만 짧은 간격으로 확인 (다른 프로그램에 끼어들지 않는다) */
    public static void Sampler()
    {
        bool prev = false; Point at = W.Cursor();
        while (!P.Stop)
        {
            try
            {
                short s = W.GetAsyncKeyState(1); bool d = (s & 0x8000) != 0; Point c = W.Cursor(); if (c != at || d) { at = c; Interlocked.Exchange(ref moved, P.T); }
                if (!prev && (d || (s & 1) != 0)) { Tap t = new Tap(); t.T = P.T; t.S = c; Interlocked.Exchange(ref moved, P.T); lock (taps) { taps.Add(t); if (taps.Count > 80) taps.RemoveAt(0); } } prev = d;
            }
            catch { }
            Thread.Sleep(15);
        }
    }
    public static bool Tapped(long a) { return Taps(a, P.T).Count > 0; }
    /* 화면을 그만 만진 지 ms 가 지났나. 키보드 입력도 보되, 15초 넘게 화면이 조용하면 넘어간다 */
    public static bool Idle(int ms) { long q = P.T - Interlocked.Read(ref moved); return q > ms && (W.IdleMs() > 3000 || q > 15000); }
    static List<Tap> Taps(long a, long b) { List<Tap> o = new List<Tap>(); lock (taps) foreach (Tap t in taps) if (t.T >= a && t.T <= b) o.Add(t); return o; }

    static IntPtr pop; static long t0; static List<Kid> kids; static string cls, title; static Spot from; static Rectangle rect; static Point org; static List<Shot> shots; static List<Dlg> dlgs; static Pix last; static long lastT;
    public static bool On { get { return pop != IntPtr.Zero; } }
    public static void Drop() { pop = IntPtr.Zero; want = 0; }
    public static void Tick()
    {
        List<IntPtr> o = Pim.Others(); if (DateTime.Today != day) { day = DateTime.Today; looks = lost = 0; }
        if (pop == IntPtr.Zero)
        {
            foreach (IntPtr w in o) { if (W.Cls(w) == "#32770") continue; List<Kid> k = Pim.Layout(w); int n = 0; foreach (Kid x in k) if (!x.Btn && x.R.Width >= 300 && x.R.Height >= 60) n++; if (n == 0) continue; pop = w; kids = k; break; }
            Missed(o.Count > 0); if (pop == IntPtr.Zero) return;
            t0 = P.T; cls = W.Cls(pop); title = W.Text(pop); rect = W.Rect(pop); org = W.ToScreen(pop, Point.Empty); shots = new List<Shot>(); dlgs = new List<Dlg>(); last = null; lastT = 0; from = null;
            List<Tap> a = Taps(t0 - 4000, t0); if (a.Count > 0) from = Spot.On(Pim.Layout(Pim.Main), W.ToClient(Pim.Main, a[a.Count - 1].S), Prof.Now.Ready ? null : W.Grab(Pim.Main));
            L.og("창 열림 " + cls + " [" + title + "] " + rect.Width + "x" + rect.Height + " ← " + (from == null ? "모름" : from.Say)); return;
        }
        if (!W.IsWindow(pop) || !W.IsWindowVisible(pop)) { foreach (Dlg d in dlgs) if (d.T1 == 0) Shut(d); pop = IntPtr.Zero; try { Learn(P.T); } catch (Exception e) { L.og("익히기 오류 " + e); } return; }
        foreach (Dlg d in dlgs) if (d.T1 == 0 && (!W.IsWindow(d.H) || !W.IsWindowVisible(d.H))) Shut(d);
        bool open = false; foreach (IntPtr w in o) { if (w == pop || !W.IsWindowEnabled(w)) continue; bool have = false; foreach (Dlg d in dlgs) if (d.T1 == 0 && d.H == w) have = true; if (!have && dlgs.Count < 12) { long tn = P.T; Thread.Sleep(150); Dlg nd = new Dlg(w); nd.T0 = tn; dlgs.Add(nd); L.og("알림창 " + dlgs[dlgs.Count - 1].Sig); } open = true; }
        if (open || P.T - lastT < 200 || !W.Alive(Pim.Main, 100)) return; lastT = P.T; Pix g = W.Grab(pop); if (g == null) return;
        if (g.Same(last) && (shots.Count == 0 || !g.Same(shots[shots.Count - 1].P))) { Shot s = new Shot(); s.T = P.T - 200; s.P = g; shots.Add(s); if (shots.Count > 14) shots.RemoveAt(2); List<Kid> k = Pim.Layout(pop); if (k.Count >= kids.Count) kids = k; } last = g;
    }
    /* [원소재]를 눌렀는데 따로 뜨는 창이 없을 때 : 화면 구조를 알려 준다 (하루 3번까지) */
    static void Missed(bool any)
    {
        foreach (Tap t in Taps(lastTap + 1, P.T)) { lastTap = t.T; Point c = W.ToClient(Pim.Main, t.S); foreach (Kid k in Pim.Layout(Pim.Main)) if (k.Btn && k.R.Contains(c) && Pim.N(k.T).StartsWith("원소재")) want = t.T; }
        if (any) want = 0; if (want == 0 || P.T - want < 6000 || Pim.Hung()) return; want = 0; L.og("원소재를 눌렀지만 뜨는 창이 없음"); if (lost++ < 3) Net.Report("nopop", 0, J.O("main", MainJson(), "wins", P.Wins(), "pc", P.Pc()), null);
    }
    /* 알림창이 닫혔다 → 마지막으로 누른 자리의 단추가 누른 단추. 누름을 놓쳤으면 그 사이 옮겨 간 커서 자리로 본다 (키보드로 닫은 것은 모름) */
    static void Shut(Dlg d)
    {
        d.T1 = P.T; List<Tap> a = Taps(d.T0, d.T1); Tap c = new Tap(); c.S = W.Cursor(); if (c.S != d.Cur) a.Insert(0, c);
        for (int i = a.Count - 1; i >= 0 && d.Hit == null; i--) foreach (Kid k in d.B) if (k.R.Contains(a[i].S)) { d.Hit = Pim.N(k.T); d.HitId = k.Id; }
    }
    public static Raw MainJson() { return J.O("cls", W.Cls(Pim.Main), "title", W.Text(Pim.Main).Length, "machine", Pim.Machine(), "rect", W.Rect(Pim.Main), "kids", Pim.Json(Pim.Layout(Pim.Main))); }

    /* 창이 닫힌 뒤 : 어느 줄의 [투입장착]을 눌렀고, 무엇을 물었고, 목록에서 없어졌는지 맞춰 본다 */
    static void Learn(long t1)
    {
        string sig = cls + "/" + rect.Width + "x" + rect.Height + "/" + Pim.Btns(kids); Prof now = Prof.Now; int miss; skip.TryGetValue(sig, out miss);
        bool same = now.Is(cls, rect, title, kids), hint = Pim.N(title).Contains("원소재") || (from != null && from.T.Contains("원소재")); foreach (Kid k in kids) if (Pim.N(k.T).Contains("원소재")) hint = true;
        if (!same && !hint && (now.Ready || miss >= 2)) return; if (shots.Count == 0) { L.og("화면을 못 찍음 (너무 빨리 닫힘)"); return; }
        List<Kid> grid = new List<Kid>(); foreach (Kid k in kids) if (!k.Btn && k.R.Width >= 300 && k.R.Height >= 40) grid.Add(k); grid.Sort(delegate(Kid a, Kid b) { return b.R.Width * b.R.Height - a.R.Width * a.R.Height; });
        Kid list = null, top = null; string before = null, after = null; List<Tap> tp = Taps(t0, t1); Shot fs = shots[0], ls = shots[shots.Count - 1]; long lim = P.T + (same || hint ? 60000 : 5000);
        foreach (Shot s in shots) if (tp.Count == 0 || s.T <= tp[0].T || fs.P.Flat()) fs = s;
        foreach (Shot s in new Shot[] { fs, ls })
        {
            foreach (Kid k in grid) if (list == null && k.R.Height >= 90) { Fnt f = Fnt.Detect(s.P, k.R, false, F ?? now.F, lim); if (f != null) { F = f; list = k; foreach (Kid x in grid) if (list.R.Contains(x.R) && x.R != list.R && x.R.Height >= 90 && F.Nums(s.P, x.R).Count > 0) list = x; Fnt.More(fs.P, list.R); Fnt.More(ls.P, list.R); } }   // 칸 안에 칸이 있으면 가장 안쪽 칸이 목록이다
            foreach (Kid k in grid) if (top == null && k != list && list != null) { Fnt f = Fnt.Detect(s.P, k.R, true, TF ?? now.TF, lim); if (f != null) { TF = f; top = k; before = f.Date(s.P, k.R); foreach (Kid x in grid) if (x != list && top.R.Contains(x.R) && x.R != top.R && f.Date(s.P, x.R) != null) top = x; } }
        }
        List<KeyValuePair<string, Pix>> im = new List<KeyValuePair<string, Pix>>();
        if (list == null) { skip[sig] = miss + 1; L.og("목록을 읽지 못함 " + cls + " " + rect.Width + "x" + rect.Height); if (hint && looks++ < 3) { im.Add(new KeyValuePair<string, Pix>("last", ls.P)); Net.Report("look", 0, Info("목록을 읽지 못함", null), im); } return; }
        /* 누른 줄 */
        Prof p = new Prof(null); string no = null; Shot sb = null; Num hit = new Num(); long tt = 0; bool gone = false, seen = false;
        foreach (Tap t in tp)
        {
            Point c = new Point(t.S.X - org.X, t.S.Y - org.Y); if (!list.R.Contains(c)) continue; Shot s = null; foreach (Shot x in shots) if (x.T <= t.T) s = x; if (s == null) continue;
            List<Num> ns = F.Nums(s.P, list.R); int bd = 40; Num b = new Num(); foreach (Num n in ns) { int d = Math.Abs(n.Y + n.H / 2 - c.Y); if (d < bd) { bd = d; b = n; } } if (bd >= 40) continue;
            Rectangle f = s.P.Face(c.X, c.Y); if (f.IsEmpty || f.Contains(b.X + 2, b.Y + b.H / 2) || f.Bottom < b.Y || f.Y > b.Y + b.H) continue;
            Shot e = null; foreach (Shot x in shots) if (x.T > t.T) e = x; bool g = false, sn = false; if (e != null) { List<Num> ne = F.Nums(e.P, list.R); sn = ne.Count > 0 || Empty(e.P, list.R, ns[0].Y); g = sn; foreach (Num n in ne) if (n.S == b.S) g = false; }
            if (no != null && gone && !g) continue; no = b.S; sb = s; hit = b; tt = t.T; gone = g; seen = sn; p.Dx = f.X - list.R.X; p.Dy = f.Y - b.Y; p.Bw = f.Width; p.Bh = f.Height; p.Ry = ns[0].Y;
            Shot cs = null; foreach (Shot x in shots) if (cs == null) { if (x == s) cs = s; else foreach (Num n in F.Nums(x.P, list.R)) if (n.S == b.S && n.X == b.X && n.Y == b.Y) cs = x; } p.Patch = cs.P.Cut(f);   // 단추 그림은 커서가 올라가기 전의 첫 화면에서
        }
        string end = no == null ? "누르지 않고 닫음" : ""; bool known = true;
        if (no != null)
        {
            if (top != null) { before = TF.Date(sb.P, top.R) ?? before; if (ls.T > tt) after = TF.Date(ls.P, top.R); }
            bool no2 = false, yes = false; foreach (Dlg d in dlgs) if (d.T0 >= tt - 200) { if (d.Hit == null || d.Edit) known = false; if (d.B.Count > 1) { if (d.C == "#32770" && (d.HitId == 2 || d.HitId == 7)) no2 = true; else if (d.Hit != null) yes = true; } p.D.Add(new string[] { d.Sig, d.Hit ?? "", "" + d.HitId }); }
            /* 창을 닫은 자리(알림창을 누른 것은 빼고 마지막에 누른 곳). 없으면 저절로 닫힌 것 */
            Rectangle pr = new Rectangle(Point.Empty, rect.Size); foreach (Tap t in Taps(tt + 1, t1)) { bool on = false; foreach (Dlg d in dlgs) if (d.R.Contains(t.S) && t.T >= d.T0 - 300 && t.T <= d.T1) on = true; Point c = new Point(t.S.X - org.X, t.S.Y - org.Y); if (!on && pr.Contains(c) && !list.R.Contains(c)) p.Out = Spot.On(kids, c, ls.P); } p.Closes = p.Out == null && !seen;
            /* 투입됐다는 증거 : 장착일자가 바뀜. 날짜를 못 읽으면 목록에서 없어짐(취소를 누르지 않았을 때)
               화면이 바뀌기 전에 [나가기]를 눌러 증거가 없어도, 확인창에 예·확인으로 답한 것까지 봤으면 누르는 순서는 익힌 것이다 */
            bool ok = before != null && after != null ? after != before : gone && !no2, blind = !ok && !seen && after == null && !no2 && (yes || p.Closes); end = blind ? "누르는 순서 확인 (결과 화면은 못 봄)" : !ok ? "눌렀지만 투입된 것을 확인하지 못함" : known ? "투입 확인" : "투입 확인, 알림창에서 누른 단추를 모름";
            if (ok || blind) { HandNo = no; HandSure = ok; HandAt = P.Kst.AddMilliseconds(tt - P.T); }
            if ((ok || blind) && known && (!now.Ready || !same || dlgs.Count > 0))
            {
                p.Line = F.Find(sb.P, new Rectangle(list.R.X, hit.Y - 3, list.R.Width, hit.H + 6), P.Mc).Count > 0; p.PC = cls; p.PT = Pim.Num(title); p.PW = rect.Width; p.PH = rect.Height; p.PB = Pim.Btns(kids); p.PL = Pim.Labels(kids); p.LC = list.C + "|" + list.Id; p.LR = list.R; if (top != null) { p.TC = top.C + "|" + top.Id; p.TR = top.R; } p.F = F; p.TF = TF; p.Go = now.Go ?? from; p.Out = p.Out ?? now.Out;
                foreach (string[] d in now.D) { bool have = false; foreach (string[] x in p.D) if (x[0] == d[0]) have = true; if (!have) p.D.Add(d); }   // 전에 본 알림창도 기억
                p.Ready = p.Line && p.Patch != null; if (!p.Line) end += ", 라인코드 " + P.Mc + " 를 화면에서 못 찾음"; if (p.Ready || !now.Ready) { p.Save(new Kv(Path.Combine(P.Dir, "learn.txt"))); Prof.Now = p; }
            }
        }
        L.og("본 결과 : " + (no ?? "-") + " " + end + " 장착일자 " + before + " → " + after); bool first = !now.Ready; if (no == null && looks++ >= 3) return;
        if (first || no == null) { im.Add(new KeyValuePair<string, Pix>("before", (sb ?? fs).P)); foreach (Dlg d in dlgs) if (im.Count < 6) im.Add(new KeyValuePair<string, Pix>("dlg", d.Img)); if (no != null && ls != sb) im.Add(new KeyValuePair<string, Pix>("after", ls.P)); }
        Prof q = Prof.Now; Net.Report(no == null ? "look" : first ? "learn" : "hand", 0, Info(end, J.O("no", no, "gone", gone, "before", before, "after", after, "ready", q.Ready, "closes", q.Closes, "go", q.Go == null ? "" : q.Go.Say, "out", q.Out == null ? "" : q.Out.Say, "line", q.Line, "font", "" + F, "topfont", "" + TF, "btn", new Rectangle(p.Dx, p.Dy, p.Bw, p.Bh), "list", list.R, "top", top == null ? Rectangle.Empty : top.R)), im); Net.Wake();
    }
    /* 목록이 비었는가 : 첫 줄 자리에 아무 글자도 없다 */
    public static bool Empty(Pix g, Rectangle list, int y) { for (int j = y - 2; j < y + 18 && j < g.Ht; j++) for (int i = list.X + 2; i < list.Right - 2 && i < g.Wd; i++) if (j >= 0 && Pix.Diff(g.P[j * g.Wd + i], 0xFFFFFF) > 60) return false; return true; }
    static Raw Info(string end, object more)
    {
        List<object> d = new List<object>(), t = new List<object>(); foreach (Dlg x in dlgs) d.Add(x.Json()); foreach (Tap x in Taps(t0 - 4000, P.T)) t.Add(new Raw("[" + (x.T - t0) + "," + (x.S.X - org.X) + "," + (x.S.Y - org.Y) + "]"));
        return J.O("end", end, "press", more, "pop", J.O("cls", cls, "title", title, "from", from == null ? "" : from.Say, "rect", rect, "kids", Pim.Json(kids)), "dlgs", d, "taps", t, "shots", shots.Count, "main", MainJson(), "pc", P.Pc());
    }
}
/* ───────────── QR 로 찍은 코일을 대신 누르기 ─────────────
   누르기 전에 확인 : 입고번호 · 소재로트 · 라인코드가 모두 화면과 같고, 익혀 둔 [투입장착] 단추 그림이 그 줄에 있어야 한다.
   누른 뒤에 확인 : 현 장착의 장착일자가 바뀌고 이 코일이 걸려 있어야 '완료'. 화면만으로 모르면 창을 다시 열어 본다.
   화면을 만지는 사람이 있으면 바로 멈춘다. 재고 목록에 없는 코일은 누르지 않으므로 두 번 투입되지 않는다. */
sealed class Res { public string St, Msg; public int Delay; public bool Count; public Res(string s, string m, int d, bool c) { St = s; Msg = m; Delay = d; Count = c; } }
sealed class Halt : Exception { public readonly Res R; public Halt(Res r) : base(r.Msg) { R = r; } }
static class Act
{
    static Point home; static long since, t0, cur, next, mine, done, wait0; static bool pressed, claimed, opened, told; static int tries, extra, sent; static string said = "", lot = "", lastMsg = "";
    static List<string> log = new List<string>(); static List<KeyValuePair<string, Pix>> im = new List<KeyValuePair<string, Pix>>(); static readonly Dictionary<long, bool> dried = new Dictionary<long, bool>();
    static void Log(string s) { log.Add((P.T - t0) + " " + s); L.og("  " + s); }
    static Halt Busy(string m) { return new Halt(new Res("busy", m, 3000, false)); }
    static Halt Again(string m, int delay) { return new Halt(new Res("retry", m, delay, true)); }
    static Halt Hand(string m) { return new Halt(new Res("manual", m, 0, true)); }
    static void Work() { Ui.Set("work", 1, lot + " 넣는 중", "화면을 만지지 마세요"); }
    static void Snap(string n, IntPtr w) { if (im.Count < 5) im.Add(new KeyValuePair<string, Pix>(n, W.Grab(w))); }
    static bool Shown(IntPtr w) { return W.IsWindow(w) && W.IsWindowVisible(w); }

    /* 사람이 만졌나 : 커서가 움직였거나 눌림이 있었다 (창이 뜨고 닫힐 때 윈도우가 스스로 만드는 입력은 세지 않는다) */
    static void Base() { home = W.Cursor(); since = P.T; }
    static bool Touched() { return W.Cursor() != home || Rec.Tapped(since); }
    /* 기다리는 동안 살피기 : 프로그램이 닫혔나 · 사람이 만졌나 · 멈췄나(멈춘 시간은 세지 않는다) */
    delegate bool Cond();
    static bool Until(int ms, Cond c)
    {
        long a = P.T; int hung = 0;
        while (P.T - a < ms)
        {
            if (P.Stop) throw Busy("도우미 종료"); if (!W.IsWindow(Pim.Main)) throw Busy("MES가 꺼짐"); if (!pressed && Touched()) throw Busy("화면을 쓰는 중");
            if (Pim.Hung()) { Thread.Sleep(200); a += 200; if ((hung += 200) > (pressed ? 1200000 : 20000)) throw Busy("MES가 멈춤"); Ui.Set("hung", 3, "MES가 멈춰 있습니다", "풀리면 이어서 넣습니다"); continue; }
            if (hung > 0) { hung = 0; Work(); } if (c()) return true; Thread.Sleep(80);
        }
        return false;
    }
    static void Nap(int ms) { Until(ms, delegate { return false; }); }
    /* 창 그림. 처리 중일 때는 덜 그려진 화면이 찍히므로 응답할 때만 찍는다 */
    static Pix Look(IntPtr w) { return W.Alive(Pim.Main, 600) ? W.Grab(w) : null; }

    /* 누르기 : 단추면 누름 메시지, 아니면 그 점에 마우스 메시지, real 이면 실제로 누른다 */
    static void Push(IntPtr h, string what) { Log("[" + what + "]"); if (!W.PostMessageW(h, 0xF5, IntPtr.Zero, IntPtr.Zero)) throw Hand("MES 단추를 누를 권한이 없음 (오류 " + Marshal.GetLastWin32Error() + ")"); }
    static void Click(IntPtr h, Point s) { W.SetCursorPos(s.X, s.Y); Thread.Sleep(40); Base(); Point c = W.ToClient(h, s); W.Mouse(h, 0x200, 0, c); if (!W.PostMessageW(h, 0, IntPtr.Zero, IntPtr.Zero)) throw Hand("MES 화면을 누를 권한이 없음 (오류 " + Marshal.GetLastWin32Error() + ")"); W.Mouse(h, 0x201, 1, c); Thread.Sleep(80); W.Mouse(h, 0x202, 0, c); }
    static void Real(Point s) { W.SetCursorPos(s.X, s.Y); Thread.Sleep(40); W.RealClick(); Thread.Sleep(80); Base(); }
    static bool Hit(IntPtr w, Spot s, string what, bool real)
    {
        IntPtr h = s.Find(w); if (h == IntPtr.Zero || !W.IsWindowVisible(h) || !s.Looks(w)) { Log("[" + what + "] 자리가 보이지 않음"); return false; }
        bool b = Kid.IsBtn(s.C); Rectangle r = W.Rect(h); Point c = b ? new Point(r.X + r.Width / 2, r.Y + r.Height / 2) : W.ToScreen(w, s.At);
        if (!real) { if (b) Push(h, what); else { Log("[" + what + "] 자리 누름"); Click(h, c); } return true; }
        if (!W.IsWindowEnabled(w) || W.Root(W.At(c)) != W.Root(w)) return false; Log("[" + what + "] 실제 누름"); Real(c); return true;
    }
    static void Shut(Dlg d, Kid k)
    {
        Log("알림창 [" + k.T + "] ← " + d.Say); d.Press(k); if (Until(2500, delegate { return !Shown(d.H); })) return;
        W.Press(k.H); if (!Until(2500, delegate { return !Shown(d.H); })) throw Hand("알림창이 닫히지 않음: " + d.Say);
    }

    /* [원소재 투입] 창 열기 */
    static IntPtr Open()
    {
        Spot s = Pim.Opener(); if (s == null) throw Hand("[원소재 투입] 단추를 찾지 못함"); List<IntPtr> old = Pim.Others(); IntPtr pop = IntPtr.Zero;
        for (int n = 0; n < 2; n++)
        {
            if (!Hit(Pim.Main, s, "원소재 투입", n > 0)) break; opened = true; mine = P.T;
            if (Until(8000, delegate
            {
                foreach (IntPtr w in Pim.Others())
                {
                    if (Prof.Now.IsPop(w)) { pop = w; return true; } if (W.Cls(w) != "#32770" || old.Contains(w)) continue;
                    Nap(200); Dlg d = new Dlg(w); if (d.B.Count != 1 || d.Edit) throw Hand("모르는 알림창: " + d.Say); Shut(d, d.B[0]); throw Again(d.Say, 120000);
                }
                return false;
            })) return pop;
        }
        throw Again("[원소재 투입] 창이 열리지 않음", 5000);
    }
    /* [나가기]로 닫기 */
    static void Finish(IntPtr pop)
    {
        if (!Shown(pop)) return; Kid k = Pim.Btn(Pim.Layout(pop), "나가기"); Spot s = k == null ? Prof.Now.Out : Spot.Of(k, Point.Empty, null); for (int n = 0; n < 3 && Shown(pop); n++)
        {
            if (n < 2 && (s == null || !Hit(pop, s, "나가기", n > 0))) continue; if (n == 2) { Log("[나가기]로 닫히지 않아 창 닫기"); W.PostMessageW(pop, 0x10, IntPtr.Zero, IntPtr.Zero); }
            if (Until(4000, delegate { foreach (IntPtr w in Pim.Others()) if (w != pop && W.Cls(w) == "#32770") { Nap(200); Dlg d = new Dlg(w); if (d.B.Count == 1) Shut(d, d.B[0]); } return !Shown(pop); })) break;
        }
        if (Shown(pop)) Log("창이 닫히지 않음"); else mine = 0;
    }
    /* 목록이 다 뜰 때까지 기다렸다가 읽기 : 같은 화면이 두 번 이어져야 한다 */
    static Pix Read(IntPtr pop, out List<Num> ns)
    {
        Prof p = Prof.Now; Pix a = null, got = null; List<Num> o = null; long blank = 0;
        if (Until(15000, delegate
        {
            if (!Shown(pop)) throw Busy("창이 닫힘"); Pix g = Look(pop); if (g == null || !g.Same(a)) { a = g; blank = 0; Thread.Sleep(120); return false; } Fnt.More(g, p.LR); o = p.F.Nums(g, p.LR); if (o.Count > 0) { got = g; return true; }
            if (blank == 0) blank = P.T; if (P.T - blank > (TopDate(g) != null ? 1500 : 9000) && Rec.Empty(g, p.LR, p.Ry)) { got = g; return true; } Thread.Sleep(120); return false;
        })) { ns = o; return got; }
        Fnt f = a == null ? null : Fnt.Detect(a, p.LR, false, null, P.T + 40000); if (f == null) { Snap("list", pop); throw Hand("목록 글자를 읽지 못함"); }
        Log("글꼴이 바뀜 " + f); p.F = f; ns = f.Nums(a, p.LR); return a;
    }
    static string TopDate(Pix g)
    {
        Prof p = Prof.Now; if (p.TR.IsEmpty || p.TF == null) return null; string s = p.TF.Date(g, p.TR); if (s != null || Rec.Empty(g, p.TR, p.TR.Bottom - 26)) return s;
        Fnt f = Fnt.Detect(g, p.TR, true, null, P.T + 3000); if (f == null) return null; p.TF = f; return f.Date(g, p.TR);
    }
    static bool TopHas(Pix g, string w) { Prof p = Prof.Now; return !p.TR.IsEmpty && p.TF != null && w.Length > 0 && p.TF.Find(g, p.TR, w).Count > 0; }
    /* 지금 걸려 있는 코일이 이 코일인가. 같은 로트 번호를 여러 입고에 쓰는 업체가 있어 그때는 중량까지 같아야 한다 */
    static bool Mounted(Pix g, Job j) { return TopHas(g, j.Lot) && (!j.Dup || TopHas(g, (j.Kg * 1000).ToString("#,##0.0", CultureInfo.InvariantCulture))); }
    static string Keys(List<Num> l) { string s = ""; foreach (Num n in l) s += n.S + "@" + n.Y + " "; return s; }
    static IntPtr List(IntPtr pop) { Kid k = Prof.Now.List(Pim.Layout(pop)); return k == null ? IntPtr.Zero : k.H; }
    /* 첫 쪽부터 넘기며 이 코일을 찾는다. first = 첫 쪽, g = 마지막에 본 쪽 */
    static bool Seek(IntPtr pop, Job j, out Pix first, out Pix g, out Num hit)
    {
        string prev = ""; first = g = null; hit = new Num(); List<Num> ns; Kid down = Pim.Btn(Pim.Layout(pop), "페이지다운"); IntPtr list = List(pop);
        for (int page = 0; page < 25; page++)
        {
            g = Read(pop, out ns); if (page == 0) first = g; string k = Keys(ns); if (k == prev) break; Log((page + 1) + "쪽 " + k); prev = k; int n = 0; foreach (Num x in ns) if (x.S == j.No) { hit = x; n++; }
            if (n > 1) { Snap("list", pop); throw Hand("같은 입고번호가 두 줄 있음"); } if (n == 1) return true; if (ns.Count == 0) break;
            Pix old = g; if (down != null) W.Press(down.H); else W.PostMessageW(list, 0x115, new IntPtr(3), IntPtr.Zero); Until(1500, delegate { Pix x = Look(pop); return x != null && !x.Same(old); });
        }
        return false;
    }
    /* 알림창에 대신 답할 단추 : 사람이 눌렀던 단추(이 코일에 대한 물음일 때만), 단추가 하나뿐이면 그것 */
    static Kid Answer(Dlg d, Job j)
    {
        bool know = false; if (!d.Edit) foreach (string[] x in Prof.Now.D) if (x[0] == d.Sig) { know = true; if (d.About(j)) foreach (Kid k in d.B) if (Pim.N(k.T) == x[1] && (x[1].Length > 0 || "" + k.Id == x[2])) return k; } if (!know) said = d.Say; return d.B.Count == 1 && !d.Edit ? d.B[0] : null;
    }

    static Res Do(Job j, bool dry)
    {
        Prof p = Prof.Now; Base(); foreach (IntPtr w in Pim.Others()) if (p.IsPop(w)) Finish(w);
        IntPtr pop = Open(); Pix first, g; Num hit; bool here = Seek(pop, j, out first, out g, out hit); string date = TopDate(first), bad = null; int adv;
        if (!here)
        {
            if (Mounted(first, j)) { Finish(pop); return new Res("synced", "이미 MES에 걸려 있음", 0, true); }
            Snap("list", pop); throw Again("MES 재고 목록에 이 코일이 없음 (작업지시 품목을 확인해 주세요)", tries == 0 ? 90000 : tries == 1 ? 300000 : 900000);
        }
        /* 찍은 뒤에 코일이 투입됐으면 덮어쓰지 않는다 */
        DateTime at; if (date != null && DateTime.TryParseExact(date, "yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture, DateTimeStyles.None, out at) && at > j.At.AddSeconds(60)) { Snap("list", pop); throw Hand("찍은 뒤에 MES에서 코일이 투입됨 (" + date.Substring(5, 11) + ")"); }
        Rectangle row = new Rectangle(p.LR.X, hit.Y - 3, p.LR.Width, hit.H + 6), b = new Rectangle(p.LR.X + p.Dx, hit.Y + p.Dy, p.Bw, p.Bh);
        if (p.F.Find(g, row, P.Mc).Count == 0) bad = "라인코드가 " + P.Mc + " 이 아님 (도우미에 정한 호기를 확인해 주세요)";
        else if (j.Lot.Length > 0 && p.F.Find(g, row, j.Lot).Count == 0) { p.F.Shape(j.Lot, out adv); if (adv <= 104) bad = "소재로트가 " + j.Lot + " 이 아님"; else Log("긴 로트 번호라 앞부분만 보임"); }
        /* 단추 확인 : 그림이 익힌 것과 같거나, 색만 다르고(커서가 올라감 등) 같은 자리에 같은 크기의 단추가 있어야 한다 */
        Pix now = g.Cut(b); if (bad == null) { int like = now == null ? 0 : now.Like(p.Patch); Rectangle f = like >= 96 ? b : g.Face(b.X + b.Width / 2, b.Y + b.Height / 2); Log("찾음 " + hit.S + " y" + hit.Y + " 단추 " + like + "% " + J.V(f)); if (Math.Abs(f.X - b.X) > 2 || Math.Abs(f.Y - b.Y) > 2 || Math.Abs(f.Width - b.Width) > 3 || Math.Abs(f.Height - b.Height) > 3) bad = "그 줄에서 [투입장착] 단추를 찾지 못함"; }
        IntPtr list = List(pop); if (bad == null && list == IntPtr.Zero) bad = "목록 칸을 찾지 못함"; if (bad != null) { Snap("list", pop); throw Hand(bad); }
        if (dry) { Snap("dry", pop); Finish(pop); return new Res("dry", "누를 자리 확인함", 0, true); }

        /* 여기서부터 투입 : 그 사이 취소됐으면 서버가 거절한다 */
        if (j.St != "processing") { if (!Net.Result(j.Id, "processing", null, false)) { Finish(pop); return new Res("busy", Net.Up ? "대기 목록에서 빠짐" : "서버 연결 안 됨", 5000, false); } claimed = true; }
        Pix q = Look(pop), qb = q == null ? null : q.Cut(b); if (qb == null || qb.Like(now) < 96 || p.F.Find(q, row, j.No).Count != 1) throw Busy("누르기 직전에 화면이 바뀜");
        List<IntPtr> old = Pim.Others(); Point s = W.ToScreen(pop, new Point(b.X + b.Width / 2, b.Y + b.Height / 2)); if (Touched()) throw Busy("화면을 쓰는 중"); bool real = P.Cf["click"] == "real" && W.At(s) == list; Log("[투입장착] " + hit.S + (real ? " 실제 누름" : "")); pressed = true; if (real) Real(s); else Click(list, s);

        /* 뒤따르는 알림창과 결과. MES 가 처리하느라 응답하지 않는 시간은 세지 않는다 */
        long tp = P.T; int seen = 0, same = 0; bool ok = false, shut = false; Pix last = null; string d2 = date;
        while (!ok && !shut && P.T - tp < (seen > 0 ? 8000 : 12000))
        {
            long q0 = P.T; Nap(120); if (!W.Alive(Pim.Main, 500)) { tp += P.T - q0; last = null; continue; } if (P.T - q0 > 1000) tp += P.T - q0 - 120;
            IntPtr w = IntPtr.Zero; foreach (IntPtr x in Pim.Others()) if (x != pop && !old.Contains(x) && W.IsWindowEnabled(x)) { w = x; break; }
            if (w != IntPtr.Zero)
            {
                Nap(250); if (!Shown(w)) continue; Dlg d = new Dlg(w); Snap("dlg", w); Kid k = Answer(d, j); if (k == null) throw Hand("확인창을 직접 눌러 주세요: " + d.Say); if (++seen > 8) throw Hand("알림창이 계속 뜸: " + d.Say); Shut(d, k); tp = P.T; last = null; continue;
            }
            if (!Shown(pop)) { shut = true; break; } Pix v = W.Grab(pop); if (v == null || !v.Same(last)) { last = v; same = 0; continue; } if (++same < 2) continue;
            here = false; foreach (Num n in p.F.Nums(v, p.LR)) if (n.S == j.No) here = true; d2 = TopDate(v); if (d2 != null && d2 != date && (!here || TopHas(v, j.Lot))) { ok = true; g = v; break; }
            if (here && seen == 0 && !real && P.T - tp > 6000 && W.At(s) == list && W.IsWindowEnabled(pop) && p.F.Find(v, row, j.No).Count == 1) { Log("메시지로 눌리지 않아 실제 누름"); real = true; Real(s); tp = P.T; P.Cf["click"] = "real"; P.Cf.Save(); }
        }
        if (!ok) { Log(shut ? "창이 닫힘 → 다시 열어 확인" : "화면으로는 알 수 없음 → 다시 열어 확인"); if (!shut) { Snap("press", pop); Finish(pop); } Nap(500); pop = Open(); here = Seek(pop, j, out first, out g, out hit); g = first; d2 = TopDate(g); ok = d2 != null && d2 != date ? !here || TopHas(g, j.Lot) : !here && d2 == null; }
        bool top = TopHas(g, j.Lot); if (!top && p.TF != null) { p.TF.Shape(j.Lot, out adv); if (adv > 114) top = true; } Snap("after", pop); Log("결과 : 목록에 " + (here ? "남음" : "없음") + " · 현 장착 " + top + " " + date + " → " + d2); Finish(pop);
        if (ok && (top || d2 == null)) return new Res("synced", "키오스크 자동 투입" + (d2 == null ? " (현 장착 글자는 확인 못 함)" : ""), 0, true);
        return new Res("error", d2 != null && d2 != date && !top ? "MES에 다른 코일이 걸렸습니다. 확인해 주세요" : said.Length > 0 ? said : here ? "눌렀지만 투입되지 않음" : "눌렀지만 현 장착이 바뀌지 않음", 0, true);
    }

    /* 시작해도 되는지. null 이면 시작, 아니면 '상태|첫 줄|둘째 줄' */
    static string Why(Job j)
    {
        string w = " 자동으로 넣습니다"; if (Pim.Hung()) return "hung|MES가 멈춰 있습니다|풀리면 " + j.Lot + w; if (W.IsIconic(Pim.Main)) return "wait|MES 창이 내려가 있습니다|창을 열면" + w;
        /* 다른 창이 떠 있으면 기다린다. 사람이 두고 간 원소재 창이나, 첫 화면을 막지 않는 창은 20초 동안 만지지 않으면 이어서 한다 */
        List<IntPtr> o = Pim.Others(); bool on = W.IsWindowEnabled(Pim.Main); if (on ? o.Count > 0 && !Rec.Idle(20000) : !(o.Count == 1 && Prof.Now.IsPop(o[0]) && Rec.Idle(20000))) return "popup|MES에 다른 창이 열려 있습니다|닫으면 " + j.Lot + w;
        if (!Rec.Idle(3000)) return "wait|화면을 쓰는 중이라 기다립니다|" + j.Lot + w; if (P.T < next) return "wait|" + j.Lot + " 잠시 뒤 다시 합니다|" + said;
        if (on) { Spot s = Pim.Opener(); IntPtr h = s == null ? IntPtr.Zero : s.Find(Pim.Main); if (h == IntPtr.Zero || !W.IsWindowVisible(h) || !W.IsWindowEnabled(h)) return "wait|[원소재 투입] 단추를 기다립니다|보이면 " + j.Lot + w; }
        return W.Alive(Pim.Main, 1500) ? null : "hung|MES가 응답하지 않습니다|풀리면 " + j.Lot + w;
    }
    public static bool Tick()
    {
        Job j = Net.Cur; string mode = Net.Mode; bool dry = mode == "dry";
        if (mine > 0 && j == null && P.T - mine < 900000 && Rec.Idle(20000) && !Pim.Hung()) foreach (IntPtr w in Pim.Others()) if (Prof.Now.IsPop(w)) { L.og("남은 창 닫기"); Rec.Drop(); pressed = true; try { Finish(w); } catch (Halt) { } mine = 0; break; }
        if (j == null || mode == "off" || !Prof.Now.Ready || (dry && dried.ContainsKey(j.Id))) return false; if (cur != j.Id) { cur = j.Id; tries = extra = 0; next = 0; said = lastMsg = ""; wait0 = P.T; told = false; }
        /* 사람이 직접 투입했으면 : 같은 코일이면 완료, 찍은 뒤에 다른 코일이면 넣지 않는다 */
        if (!dry && Rec.HandNo == j.No && Rec.HandSure && Rec.HandAt > j.At.AddMinutes(-2)) { End(j, new Res("synced", "사람이 직접 투입함", 0, true)); return true; } if (!dry && Rec.HandNo.Length > 0 && Rec.HandNo != j.No && Rec.HandAt > j.At) { End(j, new Res("manual", "찍은 뒤에 다른 코일을 직접 투입함 (" + Rec.HandNo + ")", 0, true)); return true; }
        /* 기다리는 사이 사람이 MES 를 만졌으면(작업지시 변경 등) 예정보다 먼저 다시 해 본다 */
        if (P.T < next && tries > 0 && extra < 6 && P.T - done > 20000 / P.Speed && Rec.Tapped(done)) { next = 0; extra++; tries--; }
        string why = Why(j); if (why != null) { string[] a = why.Split('|'); Ui.Set(a[0], a[0] == "hung" ? 3 : 2, a[1], a[2]); if (!told && P.T - wait0 > 300000 / P.Speed) { told = true; Net.Report("stuck", j.Id, J.O("why", why, "enabled", W.IsWindowEnabled(Pim.Main), "main", Rec.MainJson(), "wins", P.Wins(), "pc", P.Pc()), null); } return true; }
        t0 = P.T; log = new List<string>(); im = new List<KeyValuePair<string, Pix>>(); pressed = claimed = opened = false; if (tries == 0) said = ""; L.og((dry ? "연습 #" : "투입 #") + j.Id + " " + j.No + " " + j.Lot); lot = j.Lot; Rec.Drop(); Work(); Res r;
        try { r = Do(j, dry); } catch (Halt h) { r = h.R; } catch (Exception e) { L.og(e.ToString()); r = new Res("retry", "도우미 오류 " + e.Message, 60000, true); }
        /* 누르기 전에 그만뒀으면 연 창을 닫는다. 사람이 만지고 있으면 그대로 둔다 */
        if (!pressed && opened && r.St != "busy") { try { Base(); foreach (IntPtr w in Pim.Others()) if (Prof.Now.IsPop(w)) { Finish(w); break; } } catch (Halt) { } }
        if (claimed && !pressed) { Net.Result(j.Id, "pending", null, false); j.St = "pending"; } if (pressed && (r.St == "busy" || r.St == "retry")) j.St = "processing";
        Rec.Drop(); done = P.T; wait0 = P.T; if (r.Count) tries++; if (r.St == "retry" && tries >= 4) r = new Res("manual", r.Msg, 0, true); Log("→ " + r.St + " " + r.Msg);
        if (r.St == "dry" || (dry && r.St != "busy" && r.St != "retry")) { dried[j.Id] = true; Ui.Hold(2, j.Lot + " 연습 확인", r.Msg, 60000); } else if (r.St == "busy" || r.St == "retry") { next = P.T + r.Delay / P.Speed; if (r.St == "retry") { said = r.Msg; if (!dry) Net.Result(j.Id, "pending", r.Msg, false); } } else End(j, r);
        /* 기록 : 잘 된 것은 처음 3번만 그림을 붙이고, 같은 까닭이 되풀이되면 그림은 한 번만 */
        bool pic = r.St == "synced" ? P.Cf.Int("ok") <= 3 : r.Msg != lastMsg; lastMsg = r.Msg; if (r.St != "busy" || pressed || sent++ < 3) Net.Report(dry ? "dry" : "act", j.Id, J.O("no", j.No, "lot", j.Lot, "st", r.St, "msg", r.Msg, "tries", tries, "ms", P.T - t0, "log", log, "pc", P.Pc()), pic ? im : null); return true;
    }
    static void End(Job j, Res r)
    {
        L.og("끝 #" + j.Id + " " + r.St + " " + r.Msg); if (r.St == "synced") { P.Cf["ok"] = "" + (P.Cf.Int("ok") + 1); P.Cf.Save(); Ui.Hold(0, j.Lot + " 투입 완료", DateTime.Now.ToString("HH:mm") + " · " + r.Msg, 600000); } else Ui.Hold(3, j.Lot + " 은 직접 눌러 주세요", r.Msg, 1800000); Net.Result(j.Id, r.St, r.Msg, true);
    }
}

/* ───────────── 상태 표시줄 (누름이 통과하는 작은 창) ───────────── */
sealed class Ui : Form
{
    public static volatile string State = "start"; static readonly object k = new object(); static int col = 4; static string l1 = "소재 자동투입", l2 = "", h1, h2; static int hc; static long hold; static readonly Color[] C = { Color.FromArgb(22, 163, 74), Color.FromArgb(37, 99, 235), Color.FromArgb(217, 119, 6), Color.FromArgb(220, 38, 38), Color.FromArgb(100, 116, 139) };
    public static void Set(string st, int c, string a, string b) { State = st; lock (k) { col = c; l1 = a; l2 = b; } }
    public static void Hold(int c, string a, string b, int ms) { lock (k) { hc = c; h1 = a; h2 = b; hold = P.T + ms; } }      // 끝난 결과는 잠시 남겨 둔다
    public static bool Held() { lock (k) { if (P.T >= hold) return false; col = hc; l1 = h1; l2 = h2; return true; } }
    readonly Font f1 = new Font("맑은 고딕", 13, FontStyle.Bold, GraphicsUnit.Pixel), f2 = new Font("맑은 고딕", 12, FontStyle.Regular, GraphicsUnit.Pixel); string drawn = ""; Rectangle at; long since; const int Tall = 74, Low = 30;
    public Ui() { FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; TopMost = true; StartPosition = FormStartPosition.Manual; Size = new Size(250, Tall); BackColor = Color.FromArgb(15, 23, 42); DoubleBuffered = true; Text = "소재 자동투입 상태"; Opacity = 0.94; System.Windows.Forms.Timer t = new System.Windows.Forms.Timer(); t.Interval = 250; t.Tick += delegate { Beat(); }; t.Start(); }
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams { get { CreateParams p = base.CreateParams; p.ExStyle |= 0x08000000 | 0x80 | 0x20 | 0x80000; return p; } }   // 초점을 뺏지 않음 · 작업표시줄에 없음 · 누름 통과
    void Beat()
    {
        if (P.Stop) { Application.Exit(); return; } Rectangle s = Screen.PrimaryScreen.Bounds, r = Pim.Ok() && !W.IsIconic(Pim.Main) ? W.Rect(Pim.Main) : s; r.Intersect(s); if (r.Width < 300 || r.Height < 200) r = s; Rectangle w = new Rectangle(r.Right - Width - 4, r.Bottom - Height - 96, Width, Height); if (w != at) { at = w; Location = w.Location; }
        string x; int c; lock (k) { x = col + l1 + l2; c = col; } if (x != drawn) { drawn = x; since = P.T; Invalidate(); }
        int h = (c == 0 || c == 1 || c == 4) && P.T - since > 20000 ? Low : Tall; if (h != Height) { Height = h; Invalidate(); }   // 평소에는 한 줄로 줄여 화면을 가리지 않는다
    }
    protected override void OnPaint(PaintEventArgs e) { string a, b; int c; lock (k) { a = l1; b = l2; c = col; } using (SolidBrush q = new SolidBrush(C[c])) e.Graphics.FillRectangle(q, 0, 0, 7, Height); TextRenderer.DrawText(e.Graphics, a, f1, new Rectangle(14, 8, Width - 18, 20), Color.White, TextFormatFlags.Left | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix); TextRenderer.DrawText(e.Graphics, b, f2, new Rectangle(14, 31, Width - 18, 38), Color.FromArgb(203, 213, 225), TextFormatFlags.Left | TextFormatFlags.WordBreak | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix); }
}

/* ───────────── 설치 화면 ───────────── */
sealed class Setup : Form
{
    readonly Label info = new Label(), net = new Label(); readonly List<Button> bs = new List<Button>(); string pick = ""; volatile string nt = "서버 연결 확인 중…"; volatile bool fail; readonly Button go = new Button(), del = new Button();
    static Font Fo(int px, bool b) { return new Font("맑은 고딕", px, b ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel); }
    public Setup()
    {
        Text = "소재 자동투입 설치 " + P.VER; FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false; StartPosition = FormStartPosition.CenterScreen; ClientSize = new Size(640, 616); BackColor = Color.White; TopMost = true;
        Label q = new Label(); q.Text = "이 키오스크는 몇 호기입니까?"; q.Font = Fo(24, true); q.SetBounds(20, 16, 600, 36); Controls.Add(q); info.Font = Fo(14, false); info.SetBounds(20, 54, 600, 24); info.ForeColor = Color.FromArgb(71, 85, 105); Controls.Add(info);
        string[] m = (string[])P.MC.Clone(); Array.Sort(m, delegate(string a, string b) { return string.CompareOrdinal(a.Split('|')[1], b.Split('|')[1]); });
        for (int i = 0; i < m.Length; i++) { string[] a = m[i].Split('|'); Button b = new Button(); b.Text = int.Parse(a[1]) + "호기\n" + a[2] + "톤"; b.Tag = m[i]; b.Font = Fo(17, true); b.SetBounds(20 + i % 5 * 121, 86 + i / 5 * 81, 115, 75); b.FlatStyle = FlatStyle.Flat; b.Click += delegate(object s, EventArgs e) { Pick((string)((Button)s).Tag); }; bs.Add(b); Controls.Add(b); }
        net.Font = Fo(14, false); net.SetBounds(20, 496, 600, 24); Controls.Add(net); go.Font = Fo(19, true); go.SetBounds(20, 528, 430, 68); go.FlatStyle = FlatStyle.Flat; go.BackColor = Color.FromArgb(203, 213, 225); go.ForeColor = Color.White; go.Text = "호기를 먼저 누르세요"; go.Enabled = false; go.Click += delegate { Install(); }; Controls.Add(go); del.Font = Fo(15, false); del.SetBounds(460, 528, 160, 68); del.FlatStyle = FlatStyle.Flat; del.Text = P.Installed ? "끄고 지우기" : "취소"; del.Click += delegate { if (P.Installed) { if (MessageBox.Show(this, "이 키오스크에서 소재 자동투입을 끄고 지울까요?", "지우기", MessageBoxButtons.YesNo) == DialogResult.Yes) { P.Remove(); MessageBox.Show(this, "지웠습니다.", "소재 자동투입"); Close(); } } else Close(); }; Controls.Add(del);
        string now = P.Cf["mc"], see = ""; if (Pim.Find()) see = Pim.Machine(); info.Text = (Pim.Main == IntPtr.Zero ? "MES 화면을 찾지 못했습니다. PIMMES를 켜 두면 됩니다." : "MES 화면을 찾았습니다." + (see.Length > 0 ? " 화면에는 " + Ho(see) + "라고 나옵니다." : "")) + (now.Length > 0 ? " 지금 설정: " + Ho(now) : "");
        if (now.Length > 0) Pick(now); else if (see.Length > 0) Pick(see); Thread t = new Thread(delegate() { try { Net.Rpc("kiosk_poll", J.O("p_machine", "", "p_ver", P.VER).S); nt = "서버에 연결됐습니다."; } catch (Exception e) { fail = true; nt = "서버에 연결할 수 없습니다. 이 PC에 인터넷이 되는지 확인해 주세요. (" + e.Message + ")"; } }); t.IsBackground = true; t.Start(); System.Windows.Forms.Timer w = new System.Windows.Forms.Timer(); w.Interval = 200; w.Tick += delegate { if (net.Text != nt) { net.Text = nt; net.ForeColor = fail ? Color.Red : Color.FromArgb(22, 101, 52); } }; w.Start();
    }
    static string Ho(string m) { foreach (string x in P.MC) if (x == m || x.StartsWith(m + "|")) return int.Parse(x.Split('|')[1]) + "호기"; return m; }
    void Pick(string m) { foreach (string x in P.MC) if (x == m || x.StartsWith(m + "|")) pick = x; foreach (Button b in bs) { bool on = (string)b.Tag == pick; b.BackColor = on ? Color.FromArgb(29, 78, 216) : Color.White; b.ForeColor = on ? Color.White : Color.Black; } go.Enabled = true; go.BackColor = Color.FromArgb(22, 163, 74); go.Text = Ho(pick) + "로 설치"; }
    void Install()
    {
        try { P.Install(pick.Split('|')[0]); MessageBox.Show(this, Ho(pick) + " 설치가 끝났습니다.\n\n다음 소재를 바꿀 때 평소처럼 [원소재 투입] → [투입장착]을 한 번 눌러 주세요.\n그때 화면을 익힙니다. 아직은 자동으로 누르지 않습니다.", "소재 자동투입"); Close(); }
        catch (Exception e) { MessageBox.Show(this, "설치하지 못했습니다.\n" + e.Message, "소재 자동투입"); }
    }
}

/* ───────────── 시작 ───────────── */
static class P
{
    public const string VER = "1.0", KEY = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im9tbmd0eWV3ZGFxcHBobnplYXRlIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzQ4ODk4ODksImV4cCI6MjA5MDQ2NTg4OX0.Zxur3t02JHtOcXforCMSwO3i2mMaf5sViE0tXXUC0-s"; const string URL = "https://omngtyewdaqpphnzeate.supabase.co/rest/v1/rpc/", APP = "KioskInput";
    /* PIMMES 설비코드 | 호기 | 톤 */
    public static readonly string[] MC = "001|36|300,002|45|300,003|34|250,004|03|150,005|28|250,006|43|800,007|01|200,008|02|200,009|04|150,010|05|110,011|06|110,012|29|200,013|30|160,014|31|150,015|32|200,017|35|250,018|37|200,019|38|250,020|39|250,021|40|200,022|41|200,024|46|300,025|47|300,026|48|300,027|49|300".Split(',');
    public static volatile bool Stop; static readonly Stopwatch sw = Stopwatch.StartNew(); public static long T { get { return sw.ElapsedMilliseconds; } }
    public static DateTime Kst { get { return DateTime.UtcNow.AddHours(9).AddSeconds(Shift); } } public static double Shift;   // Shift: 서버 시계와의 차이(초)
    public static readonly string Dir = Path.GetDirectoryName(Application.ExecutablePath); public static readonly Kv Cf = new Kv(Path.Combine(Dir, "config.txt")); public static string Mc { get { return Cf["mc"]; } } public static string Url { get { return Cf["url"].Length > 0 ? Cf["url"] : URL; } } public static int Speed { get { return Math.Max(1, Cf.Int("speed")); } }   // Speed: 시험용(기다림 줄이기)
    /* 서버에 묻는 간격 : 켜져 있을 때 10초(서버에서 바꿀 수 있음), 꺼져 있거나 MES 가 없으면 1분 */
    public static int Every { get { int n = Cf.Int("every"); return n > 0 ? n : Net.Mode == "off" || Ui.State == "nomain" ? 60000 : Net.Secs * 1000; } } public static bool Installed { get { return File.Exists(Path.Combine(Dir, APP + ".exe")); } }
    static string Reg(string k) { try { return "" + Microsoft.Win32.Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion", k, ""); } catch { return ""; } }
    public static Raw Pc() { return J.O("os", Reg("ProductName") + " " + Reg("CurrentBuild"), "net", "" + Environment.Version, "bit", IntPtr.Size * 8, "screen", W.Screen_(), "dwm", W.Composed(), "way", Net.Way, "post", Pim.Main != IntPtr.Zero && W.PostMessageW(Pim.Main, 0, IntPtr.Zero, IntPtr.Zero), "click", Cf["click"], "ok", Cf.Int("ok")); }

    [STAThread] static void Main(string[] a)
    {
        try { ServicePointManager.SecurityProtocol = (SecurityProtocolType)(192 | 768 | 3072); } catch { try { ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072; } catch { } }
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException); Application.ThreadException += delegate(object s, ThreadExceptionEventArgs e) { L.og("화면 오류 " + e.Exception); }; Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false); string m = a.Length > 0 ? a[0] : ""; if (m == "/run") Run(); else if (m == "/remove") Remove(); else if (m == "/install" && a.Length > 1) Install(a[1]); else Application.Run(new Setup());
    }
    static EventWaitHandle Quit() { return new EventWaitHandle(false, EventResetMode.ManualReset, "Local\\SMTEC_" + APP + "_quit"); }
    static void Run()
    {
        bool mine; Mutex one = new Mutex(true, "Local\\SMTEC_" + APP, out mine); if (!mine || Mc.Length == 0) return; EventWaitHandle q = Quit(); q.Reset(); L.og("시작 " + VER + " " + Mc + " " + Pc().S); Prof.Now = new Prof(new Kv(Path.Combine(Dir, "learn.txt"))); try { Process.GetCurrentProcess().PriorityClass = ProcessPriorityClass.BelowNormal; } catch { }
        Thread[] t = { new Thread(Net.Loop), new Thread(Rec.Sampler), new Thread(Loop), new Thread(delegate() { q.WaitOne(); Stop = true; Net.Wake(); }) }; t[2].SetApartmentState(ApartmentState.STA); foreach (Thread x in t) { x.IsBackground = true; x.Start(); } Application.Run(new Ui()); Stop = true; t[2].Join(3000); L.og("끝"); GC.KeepAlive(one);
    }
    /* 화면에 나온 호기가 설치할 때 고른 호기와 다르면 그 호기 */
    static string Wrong() { string s = Pim.Machine(); return s.Length > 0 && s.Split('|')[0] != Mc ? s : ""; }
    static void Loop()
    {
        long find = 0, none = T, hello = 0; bool told = false; string bad = "";
        while (!Stop)
        {
            try
            {
                if (Pim.Ok() && !Pim.Sure && !Rec.On && T - find > 5000) { find = T; Pim.Find(); bad = Wrong(); }
                if (!Pim.Ok()) { Rec.Drop(); if (T - find > 1500) { find = T; if (Pim.Find()) { told = false; bad = Wrong(); } else { Ui.Set("nomain", 4, "MES 화면을 기다리는 중", "PIMMES를 켜면 시작합니다"); if (!told && T - none > 60000) { told = true; Net.Report("nomain", 0, J.O("wins", Wins(), "pc", Pc()), null); } } } if (!Pim.Ok()) { Thread.Sleep(300); continue; } }
                none = T; if (bad.Length > 0) { Ui.Set("wrong", 3, "이 키오스크는 " + int.Parse(bad.Split('|')[1]) + "호기입니다", "도우미에 정한 호기와 달라 멈췄습니다"); Thread.Sleep(1000); continue; }
                if (hello == 0) hello = T; if (hello > 0 && T - hello > 4000 && !Pim.Hung()) { hello = -1; Net.Report("start", 0, J.O("main", Rec.MainJson(), "ready", Prof.Now.Ready, "pc", Pc()), null); }   // 켤 때마다 화면 구조를 한 번 알린다 (그림 없음)
                Rec.Tick(); if (!Act.Tick()) Show();
            }
            catch (Exception e) { L.og("오류 " + e); Thread.Sleep(2000); }
            Thread.Sleep(120);
        }
    }
    static void Show()
    {
        string h = Mc; foreach (string x in MC) if (x.StartsWith(Mc + "|")) h = int.Parse(x.Split('|')[1]) + "호기"; string st = !Net.Up && Net.Err.Length > 0 ? "net" : Pim.Hung() ? "hung" : !Prof.Now.Ready ? "learn" : Net.Mode == "on" ? "on" : "ready"; if (st != "net" && Ui.Held()) { Ui.State = st; return; }
        if (st == "net") Ui.Set(st, 3, "서버 연결 안 됨 · " + h, "인터넷 연결을 확인해 주세요"); else if (st == "learn") Ui.Set(st, 2, "자동투입 준비 중 · " + h, "다음 소재는 평소처럼 [원소재 투입] → [투입장착]을 눌러 주세요"); else if (st == "on") Ui.Set(st, 0, "소재 자동투입 켜짐 · " + h, "코일 QR만 찍으면 됩니다"); else Ui.Set(st, st == "hung" ? 3 : 1, st == "hung" ? "MES가 멈춰 있습니다 · " + h : "자동투입 준비 끝 · " + h, st == "hung" ? "풀릴 때까지 기다립니다" : "켤 때까지는 평소처럼 눌러 주세요");
    }
    /* 떠 있는 창들의 종류·크기·단추 이름만 (제목과 글자는 보내지 않는다) */
    public static List<object> Wins() { List<object> a = new List<object>(); foreach (IntPtr w in W.Tops()) { Rectangle r = W.Rect(w); if (!W.IsWindowVisible(w) || r.Width < 200 || r.Height < 100 || a.Count > 12) continue; string n = ""; try { n = Process.GetProcessById(W.Pid(w)).ProcessName; } catch { } a.Add(J.O("exe", n, "cls", W.Cls(w), "r", r, "kids", Pim.Json(Pim.Layout(w)))); } return a; }

    static void Halt_() { using (EventWaitHandle q = Quit()) { q.Set(); for (int i = 0; i < 40; i++) { bool mine; Mutex m = new Mutex(true, "Local\\SMTEC_" + APP, out mine); if (mine) m.ReleaseMutex(); m.Close(); if (mine) break; Thread.Sleep(150); } } }
    public static void Install(string mc)
    {
        Halt_(); string exe = Path.Combine(Dir, APP + ".exe"); for (int i = 0; ; i++) try { File.Copy(Application.ExecutablePath, exe, true); break; } catch (IOException) { if (i > 20) throw; Thread.Sleep(250); }
        if (Cf["mc"] != mc) { string l = Path.Combine(Dir, "learn.txt"); if (File.Exists(l)) File.Delete(l); } Cf["mc"] = mc; Cf.Save(); using (Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run")) k.SetValue("SMTEC_" + APP, "\"" + exe + "\" /run"); Process.Start(exe, "/run");
    }
    public static void Remove()
    {
        Halt_(); using (Microsoft.Win32.RegistryKey k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run")) k.DeleteValue("SMTEC_" + APP, false); Thread.Sleep(300);
        foreach (string f in new string[] { APP + ".exe", "config.txt", "learn.txt", "log.txt", "log.txt.old", "build.txt" }) try { File.Delete(Path.Combine(Dir, f)); } catch { } try { Directory.Delete(Path.Combine(Dir, "out"), true); } catch { }
    }
}
