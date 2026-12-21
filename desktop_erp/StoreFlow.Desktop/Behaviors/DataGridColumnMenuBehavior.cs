using System;
using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace StoreFlow.Desktop.Behaviors
{
    public static class DataGridColumnMenuBehavior
    {
        // -------------------------
        // 1. Disable Auto Sort
        // -------------------------
        public static readonly DependencyProperty EnableMenuBehaviorProperty =
            DependencyProperty.RegisterAttached("EnableMenuBehavior", typeof(bool), typeof(DataGridColumnMenuBehavior), new PropertyMetadata(false, OnEnableMenuBehaviorChanged));

        public static bool GetEnableMenuBehavior(DependencyObject obj) => (bool)obj.GetValue(EnableMenuBehaviorProperty);
        public static void SetEnableMenuBehavior(DependencyObject obj, bool value) => obj.SetValue(EnableMenuBehaviorProperty, value);

        // -------------------------
        // 1b. Menu Enabled per Column
        // -------------------------
        public static readonly DependencyProperty IsMenuEnabledProperty =
            DependencyProperty.RegisterAttached("IsMenuEnabled", typeof(bool), typeof(DataGridColumnMenuBehavior), new PropertyMetadata(true));

        public static readonly PropertyPath ColumnIsMenuEnabledPath =
            new PropertyPath("Column.(0)", IsMenuEnabledProperty);

        public static bool GetIsMenuEnabled(DependencyObject obj) => (bool)obj.GetValue(IsMenuEnabledProperty);
        public static void SetIsMenuEnabled(DependencyObject obj, bool value) => obj.SetValue(IsMenuEnabledProperty, value);

        // -------------------------
        // 1c. Base Frozen Columns
        // -------------------------
        public static readonly DependencyProperty BaseFrozenColumnCountProperty =
            DependencyProperty.RegisterAttached("BaseFrozenColumnCount", typeof(int), typeof(DataGridColumnMenuBehavior), new PropertyMetadata(0));

        public static int GetBaseFrozenColumnCount(DependencyObject obj) => (int)obj.GetValue(BaseFrozenColumnCountProperty);
        public static void SetBaseFrozenColumnCount(DependencyObject obj, int value) => obj.SetValue(BaseFrozenColumnCountProperty, value);

        private static bool _isProgrammaticSort = false;

        private static void OnEnableMenuBehaviorChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is DataGrid grid)
            {
                if ((bool)e.NewValue)
                {
                    grid.Sorting += Grid_Sorting;
                }
                else
                {
                    grid.Sorting -= Grid_Sorting;
                }
            }
        }

        private static void Grid_Sorting(object sender, DataGridSortingEventArgs e)
        {
            if (!_isProgrammaticSort)
            {
                // Prevent automatic sorting on click
                e.Handled = true;
            }
        }

        // -------------------------
        // 2. Menu Button Setup
        // -------------------------
        public static readonly DependencyProperty IsMenuButtonProperty =
            DependencyProperty.RegisterAttached("IsMenuButton", typeof(bool), typeof(DataGridColumnMenuBehavior), new PropertyMetadata(false, OnIsMenuButtonChanged));

        public static bool GetIsMenuButton(DependencyObject obj) => (bool)obj.GetValue(IsMenuButtonProperty);
        public static void SetIsMenuButton(DependencyObject obj, bool value) => obj.SetValue(IsMenuButtonProperty, value);

        private static void OnIsMenuButtonChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is Button btn && (bool)e.NewValue)
            {
                btn.Click -= Btn_Click;
                btn.Click += Btn_Click;
            }
        }

        private static void Btn_Click(object sender, RoutedEventArgs e)
        {
            if (sender is Button btn && btn.ContextMenu != null)
            {
                btn.ContextMenu.PlacementTarget = btn;
                btn.ContextMenu.IsOpen = true;
                e.Handled = true;
            }
        }

        // -------------------------
        // 3. Commands
        // -------------------------
        public static readonly ICommand FreezeColumnCommand = new RelayCommand<object>(ExecuteFreezeColumn);
        public static readonly ICommand SortAscendingCommand = new RelayCommand<object>(ExecuteSortAscending);
        public static readonly ICommand SortDescendingCommand = new RelayCommand<object>(ExecuteSortDescending);

        private static void ExecuteFreezeColumn(object parameter)
        {
            var header = GetHeaderFromParameter(parameter);
            if (header?.Column == null) return;
            var dataGrid = GetParentDataGrid(header);
            if (dataGrid == null) return;
            var column = header.Column;

            int baseFrozenCount = GetBaseFrozenColumnCount(dataGrid);

            if (column.DisplayIndex < dataGrid.FrozenColumnCount)
            {
                // Unfreeze, but only if it's not a base frozen column
                if (dataGrid.FrozenColumnCount > baseFrozenCount)
                {
                    dataGrid.FrozenColumnCount--;
                    // The column goes to the end of the frozen section (now the beginning of unfrozen)
                    column.DisplayIndex = dataGrid.FrozenColumnCount;
                    SetIsFrozen(column, false);
                }
            }
            else
            {
                // Freeze
                int insertIndex = dataGrid.FrozenColumnCount;
                column.DisplayIndex = insertIndex;
                dataGrid.FrozenColumnCount++;
                SetIsFrozen(column, true);
            }
        }

        private static void ExecuteSortAscending(object parameter) => ApplySort(GetHeaderFromParameter(parameter), ListSortDirection.Ascending);
        private static void ExecuteSortDescending(object parameter) => ApplySort(GetHeaderFromParameter(parameter), ListSortDirection.Descending);

        private static void ApplySort(DataGridColumnHeader header, ListSortDirection direction)
        {
            if (header?.Column == null || string.IsNullOrEmpty(header.Column.SortMemberPath)) return;
            
            var dataGrid = GetParentDataGrid(header);
            if (dataGrid == null) return;

            foreach (var col in dataGrid.Columns)
            {
                if (col != header.Column) col.SortDirection = null;
            }
            header.Column.SortDirection = direction;
            
            var view = System.Windows.Data.CollectionViewSource.GetDefaultView(dataGrid.ItemsSource);
            if (view != null)
            {
                _isProgrammaticSort = true;
                view.SortDescriptions.Clear();
                view.SortDescriptions.Add(new SortDescription(header.Column.SortMemberPath, direction));
                _isProgrammaticSort = false;
            }
        }

        public static readonly DependencyProperty IsFrozenProperty =
            DependencyProperty.RegisterAttached("IsFrozen", typeof(bool), typeof(DataGridColumnMenuBehavior), new PropertyMetadata(false));

        public static readonly PropertyPath ColumnIsFrozenPath =
            new PropertyPath("Column.(0)", IsFrozenProperty);
        public static bool GetIsFrozen(DependencyObject obj) => (bool)obj.GetValue(IsFrozenProperty);
        public static void SetIsFrozen(DependencyObject obj, bool value) => obj.SetValue(IsFrozenProperty, value);

        private static DataGrid GetParentDataGrid(DependencyObject element)
        {
            while (element != null && !(element is DataGrid)) element = VisualTreeHelper.GetParent(element);
            return element as DataGrid;
        }

        private static DataGridColumnHeader GetHeaderFromParameter(object parameter)
        {
            if (parameter is DataGridColumnHeader header) return header;
            if (parameter is Button btn)
            {
                if (btn.Tag is DataGridColumnHeader h) return h;
                if (btn.TemplatedParent is DataGridColumnHeader th) return th;
            }
            return null;
        }

        private class RelayCommand<T> : ICommand where T : class
        {
            private readonly Action<T> _execute;
            public RelayCommand(Action<T> execute) => _execute = execute;
            public bool CanExecute(object parameter) => true;
            public void Execute(object parameter) => _execute(parameter as T);
            public event EventHandler CanExecuteChanged { add { } remove { } }
        }
    }
}
