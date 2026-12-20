using System;
using System.ComponentModel;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using StoreFlow.Desktop.Models;
using System.Windows.Threading;

namespace StoreFlow.Desktop.Behaviors
{
    public static class GridStatePersistenceBehavior
    {
        public static readonly DependencyProperty StateProperty =
            DependencyProperty.RegisterAttached(
                "State",
                typeof(DataGridState),
                typeof(GridStatePersistenceBehavior),
                new PropertyMetadata(null, OnStateChanged));

        public static DataGridState GetState(DependencyObject obj) => (DataGridState)obj.GetValue(StateProperty);
        public static void SetState(DependencyObject obj, DataGridState value) => obj.SetValue(StateProperty, value);

        private static void OnStateChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is DataGrid grid)
            {
                if (e.OldValue is DataGridState oldState && e.NewValue == null)
                {
                    // If the binding is disconnected (e.g. navigating away), save the state immediately!
                    SaveGridStateTo(grid, oldState);
                }

                grid.Loaded -= Grid_Loaded;
                grid.Unloaded -= Grid_Unloaded;

                if (e.NewValue != null)
                {
                    grid.Loaded += Grid_Loaded;
                    grid.Unloaded += Grid_Unloaded;
                }
            }
        }

        private static void Grid_Loaded(object sender, RoutedEventArgs e)
        {
            if (sender is DataGrid grid)
            {
                var state = GetState(grid);
                if (state == null) return;

                // Dispatch to ensure visual tree (like ScrollViewer) is fully built
                grid.Dispatcher.InvokeAsync(() =>
                {
                    // Restore Scroll
                    var sv = FindScrollViewer(grid);
                    if (sv != null)
                    {
                        sv.ScrollToHorizontalOffset(state.HorizontalScrollOffset);
                        sv.ScrollToVerticalOffset(state.VerticalScrollOffset);
                    }

                    // Restore FrozenColumnCount
                    int baseFrozenCount = DataGridColumnMenuBehavior.GetBaseFrozenColumnCount(grid);
                    grid.FrozenColumnCount = Math.Max(state.FrozenColumnCount, baseFrozenCount);

                    // Restore Columns
                    foreach (var column in grid.Columns)
                    {
                        var colId = GetColumnId(grid, column);
                        if (state.Columns.TryGetValue(colId, out var colState))
                        {
                            if (DataGridColumnMenuBehavior.GetIsMenuEnabled(column))
                            {
                                try { column.DisplayIndex = colState.DisplayIndex; } catch { }
                            }
                            column.SortDirection = colState.SortDirection;
                            DataGridColumnMenuBehavior.SetIsFrozen(column, colState.IsFrozen);
                        }
                    }

                    // Force non-menu columns (like Checkbox) to stay at their base positions
                    var fixedColumns = grid.Columns.Where(c => !DataGridColumnMenuBehavior.GetIsMenuEnabled(c)).ToList();
                    for (int i = 0; i < fixedColumns.Count; i++)
                    {
                        if (fixedColumns[i].DisplayIndex != i)
                        {
                            fixedColumns[i].DisplayIndex = i;
                        }
                    }

                    // Re-apply sorting to CollectionView if there is a sort
                    var sortedCol = grid.Columns.FirstOrDefault(c => c.SortDirection != null);
                    if (sortedCol != null && !string.IsNullOrEmpty(sortedCol.SortMemberPath))
                    {
                        var view = System.Windows.Data.CollectionViewSource.GetDefaultView(grid.ItemsSource);
                        if (view != null)
                        {
                            view.SortDescriptions.Clear();
                            view.SortDescriptions.Add(new SortDescription(sortedCol.SortMemberPath, sortedCol.SortDirection.Value));
                        }
                    }
                }, DispatcherPriority.Loaded);
            }
        }

        private static void Grid_Unloaded(object sender, RoutedEventArgs e)
        {
            if (sender is DataGrid grid)
            {
                SaveGridState(grid);
            }
        }

        private static void SaveGridState(DataGrid grid)
        {
            var state = GetState(grid);
            if (state == null) return;
            SaveGridStateTo(grid, state);
        }

        private static void SaveGridStateTo(DataGrid grid, DataGridState state)
        {
            // Save Scroll
            var sv = FindScrollViewer(grid);
            if (sv != null)
            {
                state.HorizontalScrollOffset = sv.HorizontalOffset;
                state.VerticalScrollOffset = sv.VerticalOffset;
            }

            // Save FrozenColumnCount
            state.FrozenColumnCount = grid.FrozenColumnCount;

            // Save Columns
            state.Columns.Clear();
            foreach (var column in grid.Columns)
            {
                var colId = GetColumnId(grid, column);
                state.Columns[colId] = new ColumnState
                {
                    DisplayIndex = column.DisplayIndex,
                    SortDirection = column.SortDirection,
                    IsFrozen = DataGridColumnMenuBehavior.GetIsFrozen(column)
                };
            }
        }

        private static string GetColumnId(DataGrid grid, DataGridColumn column)
        {
            var header = column.Header?.ToString();
            if (!string.IsNullOrWhiteSpace(header)) return header;
            if (!string.IsNullOrWhiteSpace(column.SortMemberPath)) return column.SortMemberPath;
            int idx = grid.Columns.IndexOf(column);
            return $"col_{idx}";
        }

        private static ScrollViewer? FindScrollViewer(DependencyObject depObj)
        {
            if (depObj is ScrollViewer viewer) return viewer;

            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(depObj); i++)
            {
                var child = VisualTreeHelper.GetChild(depObj, i);
                var result = FindScrollViewer(child);
                if (result != null) return result;
            }
            return null;
        }
    }
}
