using System;
using System.Collections;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Linq;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;

namespace StoreFlow.Desktop.Controls
{
    public partial class MultiSelectFilter : UserControl, INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler? PropertyChanged;
        protected void OnPropertyChanged(string propertyName) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));

        public static readonly DependencyProperty ItemsSourceProperty = DependencyProperty.Register(
            nameof(ItemsSource), typeof(IEnumerable), typeof(MultiSelectFilter),
            new PropertyMetadata(null, OnItemsSourceChanged));

        public static readonly DependencyProperty SelectedSingleItemProperty = DependencyProperty.Register(
            nameof(SelectedSingleItem), typeof(object), typeof(MultiSelectFilter),
            new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.BindsTwoWayByDefault, OnSelectedSingleItemChanged));

        public static readonly DependencyProperty DisplayMemberPathProperty = DependencyProperty.Register(
            nameof(DisplayMemberPath), typeof(string), typeof(MultiSelectFilter),
            new PropertyMetadata(string.Empty));

        public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(
            nameof(Title), typeof(string), typeof(MultiSelectFilter),
            new PropertyMetadata("Sélectionner"));

        public IEnumerable ItemsSource
        {
            get => (IEnumerable)GetValue(ItemsSourceProperty);
            set => SetValue(ItemsSourceProperty, value);
        }

        public object SelectedSingleItem
        {
            get => GetValue(SelectedSingleItemProperty);
            set => SetValue(SelectedSingleItemProperty, value);
        }

        public string DisplayMemberPath
        {
            get => (string)GetValue(DisplayMemberPathProperty);
            set => SetValue(DisplayMemberPathProperty, value);
        }

        public string Title
        {
            get => (string)GetValue(TitleProperty);
            set => SetValue(TitleProperty, value);
        }

        public ObservableCollection<MultiSelectItemViewModel> FilteredItems { get; } = new ObservableCollection<MultiSelectItemViewModel>();
        
        private List<MultiSelectItemViewModel> _allItems = new List<MultiSelectItemViewModel>();

        private string _searchText = string.Empty;
        public string SearchText
        {
            get => _searchText;
            set
            {
                _searchText = value;
                OnPropertyChanged(nameof(SearchText));
                ApplyFilter();
            }
        }

        private string _displayText = string.Empty;
        public string DisplayText
        {
            get => _displayText;
            set { _displayText = value; OnPropertyChanged(nameof(DisplayText)); }
        }

        public string ItemsCountText => $"{FilteredItems.Count} éléments";

        private bool _isUpdatingFromCode = false;

        public MultiSelectFilter()
        {
            InitializeComponent();
            LayoutRoot.DataContext = this;
            DisplayText = Title;
        }

        private static void OnItemsSourceChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is MultiSelectFilter filter)
            {
                filter.PopulateItems();
            }
        }

        private static void OnSelectedSingleItemChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is MultiSelectFilter filter && !filter._isUpdatingFromCode)
            {
                filter.SyncSelectionFromSingleItem();
            }
        }

        private void PopulateItems()
        {
            _allItems.Clear();
            if (ItemsSource != null)
            {
                foreach (var item in ItemsSource)
                {
                    string display = GetPropertyValue(item, DisplayMemberPath);
                    var vm = new MultiSelectItemViewModel { Item = item, DisplayText = display };
                    vm.PropertyChanged += Item_PropertyChanged;
                    _allItems.Add(vm);
                }
            }
            ApplyFilter();
            SyncSelectionFromSingleItem();
        }

        private void ApplyFilter()
        {
            FilteredItems.Clear();
            var query = _allItems.AsEnumerable();
            
            if (!string.IsNullOrWhiteSpace(SearchText))
            {
                var lowerSearch = SearchText.ToLowerInvariant();
                query = query.Where(x => x.DisplayText.ToLowerInvariant().Contains(lowerSearch));
            }

            foreach (var item in query)
            {
                FilteredItems.Add(item);
            }
            
            OnPropertyChanged(nameof(ItemsCountText));
        }

        private void SyncSelectionFromSingleItem()
        {
            _isUpdatingFromCode = true;
            
            var selected = SelectedSingleItem;
            foreach (var item in _allItems)
            {
                if (selected != null && item.Item != null && item.Item.Equals(selected))
                    item.IsSelected = true;
                else
                    item.IsSelected = false;
            }
            
            UpdateDisplayText();
            _isUpdatingFromCode = false;
        }

        private void Item_PropertyChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (e.PropertyName == nameof(MultiSelectItemViewModel.IsSelected) && !_isUpdatingFromCode)
            {
                _isUpdatingFromCode = true;

                // Single-Value Compatibility Mode
                var changedItem = sender as MultiSelectItemViewModel;
                if (changedItem != null && changedItem.IsSelected)
                {
                    // Uncheck all others
                    foreach (var item in _allItems)
                    {
                        if (item != changedItem)
                        {
                            item.IsSelected = false;
                        }
                    }
                    SelectedSingleItem = changedItem.Item;
                }
                else if (changedItem != null && !changedItem.IsSelected)
                {
                    // If unchecked the only selected item
                    SelectedSingleItem = null;
                }

                UpdateDisplayText();
                _isUpdatingFromCode = false;
            }
        }

        private void UpdateDisplayText()
        {
            var selected = _allItems.FirstOrDefault(x => x.IsSelected);
            if (selected != null)
            {
                DisplayText = selected.DisplayText;
            }
            else
            {
                DisplayText = Title;
            }
        }

        private string GetPropertyValue(object obj, string propertyName)
        {
            if (obj == null) return string.Empty;
            if (obj is string str) return str;
            if (string.IsNullOrEmpty(propertyName)) return obj.ToString() ?? string.Empty;

            var prop = obj.GetType().GetProperty(propertyName);
            if (prop != null)
            {
                var val = prop.GetValue(obj, null);
                return val?.ToString() ?? string.Empty;
            }
            return obj.ToString() ?? string.Empty;
        }

        private void TriggerButton_Click(object sender, RoutedEventArgs e)
        {
            MainPopup.IsOpen = !MainPopup.IsOpen;
            if (MainPopup.IsOpen)
            {
                SearchTextBox.Focus();
            }
        }

        private void SelectAll_Click(object sender, RoutedEventArgs e)
        {
            // In Single-Value mode, Select All doesn't make sense to bind to a single item.
            // We just clear selection if they click it, or select first.
            // Given the requirement, we act as a Single-Select dropdown masked as Multi-Select.
            ClearSelection();
        }

        private void Clear_Click(object sender, RoutedEventArgs e)
        {
            ClearSelection();
        }

        private void ClearSelection()
        {
            _isUpdatingFromCode = true;
            foreach (var item in _allItems)
            {
                item.IsSelected = false;
            }
            SelectedSingleItem = null;
            UpdateDisplayText();
            _isUpdatingFromCode = false;
        }

        private void Cancel_Click(object sender, RoutedEventArgs e)
        {
            MainPopup.IsOpen = false;
        }

        private void Apply_Click(object sender, RoutedEventArgs e)
        {
            MainPopup.IsOpen = false;
        }
    }

    public class MultiSelectItemViewModel : INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler? PropertyChanged;
        protected void OnPropertyChanged(string propertyName) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));

        public object? Item { get; set; }
        public string DisplayText { get; set; } = string.Empty;

        private bool _isSelected;
        public bool IsSelected
        {
            get => _isSelected;
            set
            {
                if (_isSelected != value)
                {
                    _isSelected = value;
                    OnPropertyChanged(nameof(IsSelected));
                }
            }
        }
    }
}
