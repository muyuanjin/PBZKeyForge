using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace PBZKeyForge
{
    internal sealed class BindingPanelButton : EditorButton
    {
        protected override void OnPaint(PaintEventArgs e)
        {
            Color fill = Parent == null ? EditorTheme.Surface : Parent.BackColor;
            EditorArtwork.ClearSurface(this, e.Graphics, Hovered && Enabled ? EditorTheme.Hover : fill);
            TextRenderer.DrawText(e.Graphics, Text, Font, ClientRectangle, Enabled ? ForeColor : EditorTheme.Muted,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis);
            if (Focused && ShowFocusCues) ControlPaint.DrawFocusRectangle(e.Graphics, Rectangle.Inflate(ClientRectangle, -3, -3));
        }
    }

    internal sealed partial class RelationshipButton
    {
        internal static readonly Color SelectedSurface = Color.FromArgb(43, 39, 53);
        public bool Compact, Selected;
        public int CommandsWidth;
        void PaintCompact(PaintEventArgs e)
        {
            float scale = e.Graphics.DpiX / 96f;
            EditorArtwork.ClearSurface(this, e.Graphics, Selected ? SelectedSurface : Hovered ? EditorTheme.Hover : EditorTheme.Floating);
            int inset = (int)(10 * scale), iconSize = (int)(24 * scale), left = inset * 2 + iconSize;
            int titleWidth = Math.Max(1, Width - left - inset);
            Image icon = EditorArtwork.ActionIcon(ActionId);
            e.Graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
            if (icon != null) e.Graphics.DrawImage(icon, new Rectangle(inset, inset + 2, iconSize, iconSize));
            else
            {
                e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                using (var pen = new Pen(EditorTheme.Muted, 1.5f * scale))
                {
                    float x = inset + iconSize / 2f, center = inset + iconSize / 2f;
                    e.Graphics.DrawEllipse(pen, x - 10 * scale, center - 10 * scale, 20 * scale, 20 * scale);
                    e.Graphics.DrawLines(pen, new[] { new PointF(x - 5 * scale, center + 5 * scale), new PointF(x, center - 5 * scale), new PointF(x + 5 * scale, center) });
                }
            }
            using (var titleFont = new Font(Font, Removed ? FontStyle.Strikeout : Font.Style))
                TextRenderer.DrawText(e.Graphics, Text, titleFont, new Rectangle(left, inset, titleWidth, Font.Height), Removed ? EditorTheme.Muted : EditorTheme.Ink,
                    TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding);
            int command = Math.Max((int)(26 * scale), Font.Height + (int)(6 * scale));
            int y = inset + Font.Height + (int)(4 * scale);
            using (var small = new Font(Font.FontFamily, Math.Max(8f, Font.Size - 1f)))
            {
                string state = Pending ? I18n.Str(IsOffline ? "offline.pending" : "views.pending")
                    : Removed ? I18n.Str("views.removedshort") : null;
                string kind = IdentityText + " · " + DetailText + (state == null ? "" : " · " + state);
                BindingStatus.Dot(e.Graphics, Removed ? BindingStatus.Factory : Pending ? BindingStatus.Pending : KeyEnhancementOwned ? EditorTheme.KeyEnhancement : Custom ? BindingStatus.Custom : BindingStatus.Factory,
                    left, y + (command - (int)(5 * scale)) / 2, (int)(5 * scale));
                TextRenderer.DrawText(e.Graphics, kind, small, new Rectangle(left + (int)(11 * scale), y, Math.Max(1, Width - left - CommandsWidth - (int)(16 * scale)), command),
                    Pending ? BindingStatus.Pending : EditorTheme.Muted, TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding);
            }
            if (Selected) using (var brush = new SolidBrush(EditorTheme.KeyEnhancement)) e.Graphics.FillRectangle(brush, 0, 0, Math.Max(2, (int)(3 * scale)), Height);
            if (Focused && ShowFocusCues) ControlPaint.DrawFocusRectangle(e.Graphics, Rectangle.Inflate(ClientRectangle, -4, -4));
        }
    }
}
