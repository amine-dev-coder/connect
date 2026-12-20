using System;
using System.Collections;
using System.Collections.Specialized;
using System.ComponentModel;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace StoreFlow.Desktop.Controls
{
    public partial class ModernMultiSelectComboBox : UserControl, INotifyPropertyChanged
    {
        public ModernMultiSelectComboBox()
        {
            InitializeComponent();
            Loaded += OnControlLoaded;
            Unloaded += OnControlUnloaded;
        }

        private void OnControlLoaded(object sender, RoutedEventArgs e)
        {
            if (ItemsSource is INotifyCollectionChanged collection)
            {
                collection.CollectionChanged -= OnCollectionChanged;
                collection.CollectionChanged += OnCollectionChanged;
            }
            AttachItemPropertyChangeHandlers(ItemsSource);
        }

        private void OnControlUnloaded(object sender, RoutedEventArgs e)
        {
            if (ItemsSource is INotifyCollectionChanged collection)
            {
                collection.CollectionChanged -= OnCollectionChanged;
            }
            DetachItemPropertyChangeHandlers(ItemsSource);
            _snapshot.Clear();
        }

        public static readonly DependencyProperty ItemsSourceProperty =
            DependencyProperty.Register("ItemsSource", typeof(IEnumerable), typeof(ModernMultiSelectComboBox), new PropertyMetadata(null, OnItemsSourceChanged));

        public IEnumerable ItemsSource
        {
            get { return (IEnumerable)GetValue(ItemsSourceProperty); }
            set { SetValue(ItemsSourceProperty, value); }
        }

        public static readonly DependencyProperty DefaultTextProperty =
            DependencyProperty.Register("DefaultText", typeof(string), typeof(ModernMultiSelectComboBox), new PropertyMetadata("Sélectionner...", OnDefaultTextChanged));

        public string DefaultText
        {
            get { return (string)GetValue(DefaultTextProperty); }
            set { SetValue(DefaultTextProperty, value); }
        }

        private static void OnItemsSourceChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            var control = (ModernMultiSelectComboBox)d;
            control._snapshot.Clear();
            if (e.OldValue is INotifyCollectionChanged oldCollection)
            {
                oldCollection.CollectionChanged -= control.OnCollectionChanged;
            }
            control.DetachItemPropertyChangeHandlers(e.OldValue as IEnumerable);

            if (e.NewValue is INotifyCollectionChanged newCollection)
            {
                newCollection.CollectionChanged -= control.OnCollectionChanged;
                newCollection.CollectionChanged += control.OnCollectionChanged;
            }

            control.AttachItemPropertyChangeHandlers(e.NewValue as IEnumerable);
            control.UpdateHeaderText();
        }

        private static void OnDefaultTextChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            var control = (ModernMultiSelectComboBox)d;
            control.UpdateHeaderText();
        }

        public static readonly DependencyProperty ApplyCommandProperty =
            DependencyProperty.Register("ApplyCommand", typeof(ICommand), typeof(ModernMultiSelectComboBox), new PropertyMetadata(null));

        public ICommand ApplyCommand
        {
            get { return (ICommand)GetValue(ApplyCommandProperty); }
            set { SetValue(ApplyCommandProperty, value); }
        }

        private System.Collections.Generic.Dictionary<object, bool> _snapshot = new();

        private void ToggleButton_Checked(object sender, RoutedEventArgs e)
        {
            _snapshot.Clear();
            if (ItemsSource != null)
            {
                foreach (var item in ItemsSource)
                {
                    if (item is INotifyPropertyChanged)
                    {
                        var prop = item.GetType().GetProperty("IsSelected");
                        if (prop != null && prop.GetValue(item) is bool isSelected)
                        {
                            _snapshot[item] = isSelected;
                        }
                    }
                }
            }
        }

        private void AnnulerButton_Click(object sender, RoutedEventArgs e)
        {
            if (ItemsSource != null)
            {
                foreach (var item in ItemsSource)
                {
                    if (_snapshot.TryGetValue(item, out bool wasSelected))
                    {
                        var prop = item.GetType().GetProperty("IsSelected");
                        if (prop != null)
                        {
                            prop.SetValue(item, wasSelected);
                        }
                    }
                }
            }
            ToggleButton.IsChecked = false;
        }

        private void ApplyButton_Click(object sender, RoutedEventArgs e)
        {
            ToggleButton.IsChecked = false;
            ApplyCommand?.Execute(null);
        }

        private void OnCollectionChanged(object? sender, NotifyCollectionChangedEventArgs e)
        {
            if (e.OldItems != null)
            {
                foreach (var item in e.OldItems)
                {
                    if (item is INotifyPropertyChanged npc)
                    {
                        npc.PropertyChanged -= Item_PropertyChanged;
                    }
                }
            }

            if (e.NewItems != null)
            {
                foreach (var item in e.NewItems)
                {
                    if (item is INotifyPropertyChanged npc)
                    {
                        npc.PropertyChanged += Item_PropertyChanged;
                    }
                }
            }

            UpdateHeaderText();
        }

        private void AttachItemPropertyChangeHandlers(IEnumerable? items)
        {
            if (items == null) return;
            foreach (var item in items)
            {
                if (item is INotifyPropertyChanged npc)
                {
                    npc.PropertyChanged -= Item_PropertyChanged;
                    npc.PropertyChanged += Item_PropertyChanged;
                }
            }
        }

        private void DetachItemPropertyChangeHandlers(IEnumerable? items)
        {
            if (items == null) return;
            foreach (var item in items)
            {
                if (item is INotifyPropertyChanged npc)
                {
                    npc.PropertyChanged -= Item_PropertyChanged;
                }
            }
        }

        private void Item_PropertyChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (e.PropertyName == "IsSelected")
            {
                UpdateHeaderText();
            }
        }

        private string _headerText = string.Empty;
        public string HeaderText
        {
            get => _headerText;
            set
            {
                if (_headerText != value)
                {
                    _headerText = value;
                    PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(HeaderText)));
                }
            }
        }

        private void SelectAllCheckBox_Click(object sender, RoutedEventArgs e)
        {
            if (ItemsSource == null) return;

            bool isChecked = SelectAllCheckBox.IsChecked == true;
            
            var selectableItems = ItemsSource.OfType<StoreFlow.Desktop.Models.ISelectableItem>();
            foreach (var item in selectableItems)
            {
                item.IsSelected = isChecked;
            }
        }

        private void UpdateHeaderText()
        {
            if (ItemsSource == null)
            {
                HeaderText = DefaultText;
                if (SelectAllCheckBox != null) SelectAllCheckBox.IsChecked = false;
                return;
            }

            var selectableItems = ItemsSource.OfType<StoreFlow.Desktop.Models.ISelectableItem>().ToList();
            var totalItems = selectableItems.Count;
            var selectedItems = selectableItems.Where(x => x.IsSelected).ToList();

            if (SelectAllCheckBox != null)
            {
                if (selectedItems.Count == 0)
                    SelectAllCheckBox.IsChecked = false;
                else if (selectedItems.Count == totalItems)
                    SelectAllCheckBox.IsChecked = true;
                else
                    SelectAllCheckBox.IsChecked = null;
            }

            if (selectedItems.Count == 0)
            {
                HeaderText = DefaultText;
            }
            else if (selectedItems.Count == 1)
            {
                HeaderText = selectedItems[0].DisplayText ?? selectedItems[0].ToString();
            }
            else if (selectedItems.Count == totalItems)
            {
                HeaderText = "Tous sélectionnés";
            }
            else
            {
                HeaderText = $"{selectedItems.Count} sélectionnés";
            }
        }

        public event PropertyChangedEventHandler? PropertyChanged;

        // Ensure popup closes when clicking outside
        protected override void OnPreviewMouseDown(MouseButtonEventArgs e)
        {
            base.OnPreviewMouseDown(e);
            
            if (Popup.IsOpen && !Popup.IsKeyboardFocusWithin)
            {
                var pos = e.GetPosition(ToggleButton);
                if (pos.X < 0 || pos.Y < 0 || pos.X > ToggleButton.ActualWidth || pos.Y > ToggleButton.ActualHeight)
                {
                    // Clicked outside toggle button and popup, so let it close normally or handle it here
                    // Popup with StaysOpen="False" usually closes itself, but just in case:
                }
            }
        }
    }
}
