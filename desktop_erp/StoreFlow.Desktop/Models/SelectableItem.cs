using System.ComponentModel;
using System.Runtime.CompilerServices;

namespace StoreFlow.Desktop.Models
{
    public interface ISelectableItem
    {
        bool IsSelected { get; set; }
        string DisplayText { get; set; }
    }

    public class SelectableItem<T> : ISelectableItem, INotifyPropertyChanged
    {
        private bool _isSelected;
        public bool IsSelected
        {
            get => _isSelected;
            set
            {
                if (_isSelected != value)
                {
                    _isSelected = value;
                    OnPropertyChanged();
                }
            }
        }

        public T Item { get; set; }

        public string DisplayText { get; set; }

        public SelectableItem(T item, string? displayText = null, bool isSelected = false)
        {
            Item = item;
            DisplayText = displayText ?? item?.ToString() ?? string.Empty;
            _isSelected = isSelected;
        }

        public event PropertyChangedEventHandler? PropertyChanged;
        protected void OnPropertyChanged([CallerMemberName] string? propertyName = null)
        {
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
        }
    }
}
