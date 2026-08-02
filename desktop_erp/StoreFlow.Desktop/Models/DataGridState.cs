using System.Collections.Generic;
using System.ComponentModel;

namespace StoreFlow.Desktop.Models
{
    public class DataGridState
    {
        public double HorizontalScrollOffset { get; set; } = 0;
        public double VerticalScrollOffset { get; set; } = 0;
        public int FrozenColumnCount { get; set; } = 0;
        
        // Dictionary mapping Header/Binding Path to its visual state
        public Dictionary<string, ColumnState> Columns { get; set; } = new Dictionary<string, ColumnState>();
    }

    public class ColumnState
    {
        public int DisplayIndex { get; set; }
        public ListSortDirection? SortDirection { get; set; }
        public bool IsFrozen { get; set; }
    }
}
