using System.Windows;

namespace StoreFlow.Desktop.Utils
{
    /// <summary>
    /// Freezable proxy to expose ancestor ViewModel properties inside DataGridColumn bindings.
    /// </summary>
    public class BindingProxy : Freezable
    {
        protected override Freezable CreateInstanceCore() => new BindingProxy();

        public object? Data
        {
            get => GetValue(DataProperty);
            set => SetValue(DataProperty, value);
        }

        public static readonly DependencyProperty DataProperty =
            DependencyProperty.Register(
                nameof(Data),
                typeof(object),
                typeof(BindingProxy),
                new UIPropertyMetadata(null));
    }
}
