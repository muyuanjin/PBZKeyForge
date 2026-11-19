using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;

namespace PBZKeyForge
{
    public sealed class BindingFunctionList : DataGridView
    {
        IList<BindingFunction> items = new BindingFunction[0];
        bool selecting;
        public IList<BindingFunction> Items { get { return items; } }
        public event DrawItemEventHandler DrawItem;
        public event EventHandler SelectedIndexChanged;
        public int ItemHeight { get { return RowTemplate.Height; } set { RowTemplate.Height = value; } }
        public IList<BindingFunction> SelectedItems
        { get { return SelectedRows.Cast<DataGridViewRow>().OrderBy(row => row.Index).Select(row => items[row.Index]).ToArray(); } }
        public BindingFunction SelectedItem
        {
            get { int index = SelectedIndex; return index < 0 ? null : items[index]; }
            set { SelectedIndex = items.IndexOf(value); }
        }
        public int SelectedIndex
        {
            get { return SelectedRows.Cast<DataGridViewRow>().Select(row => row.Index).DefaultIfEmpty(-1).Min(); }
            set
            {
                selecting = true;
                try
                {
                    ClearSelection();
                    if (value >= 0) { CurrentCell = Rows[value].Cells[0]; Rows[value].Selected = true; }
                }
                finally { selecting = false; }
                NotifySelection();
            }
        }
        public BindingFunctionList()
        {
            DoubleBuffered = true; VirtualMode = true; ReadOnly = true;
            AllowUserToAddRows = AllowUserToDeleteRows = AllowUserToResizeRows = AllowUserToResizeColumns = false;
            AutoGenerateColumns = false; AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill;
            AutoSizeRowsMode = DataGridViewAutoSizeRowsMode.None;
            ColumnHeadersVisible = RowHeadersVisible = false; CellBorderStyle = DataGridViewCellBorderStyle.None;
            SelectionMode = DataGridViewSelectionMode.FullRowSelect; MultiSelect = true;
            BackgroundColor = EditorTheme.Surface; ForeColor = EditorTheme.Ink; ScrollBars = ScrollBars.Vertical;
            DefaultCellStyle = new DataGridViewCellStyle { BackColor = EditorTheme.Surface, ForeColor = EditorTheme.Ink,
                SelectionBackColor = EditorTheme.Hover, SelectionForeColor = EditorTheme.Ink };
            Columns.Add(new DataGridViewTextBoxColumn { Name = "function", SortMode = DataGridViewColumnSortMode.NotSortable });
            CellValueNeeded += delegate(object sender, DataGridViewCellValueEventArgs e) { e.Value = items[e.RowIndex].Label; };
        }
        public void SetItems(BindingFunction[] values)
        {
            SuspendLayout(); selecting = true;
            try
            {
                CurrentCell = null; RowCount = 0;
                items = Array.AsReadOnly(values); RowCount = values.Length; ClearSelection();
            }
            finally { selecting = false; ResumeLayout(true); }
            NotifySelection();
        }
        public void ClearSelected() { SelectedIndex = -1; }
        public void SetSelected(int index, bool selected) { Rows[index].Selected = selected; }
        public int IndexFromPoint(Point point) { return HitTest(point.X, point.Y).RowIndex; }
        void NotifySelection() { if (!selecting && SelectedIndexChanged != null) SelectedIndexChanged(this, EventArgs.Empty); }
        protected override void Dispose(bool disposing) { if (disposing) selecting = true; base.Dispose(disposing); }
        protected override void OnSelectionChanged(EventArgs e) { base.OnSelectionChanged(e); NotifySelection(); }
        protected override void OnCellPainting(DataGridViewCellPaintingEventArgs e)
        {
            if (e.RowIndex >= 0 && DrawItem != null)
            {
                var state = (e.State & DataGridViewElementStates.Selected) != 0 ? DrawItemState.Selected : DrawItemState.None;
                DrawItem(this, new DrawItemEventArgs(e.Graphics, Font, e.CellBounds, e.RowIndex, state)); e.Handled = true;
            }
            else base.OnCellPainting(e);
        }
    }
}
