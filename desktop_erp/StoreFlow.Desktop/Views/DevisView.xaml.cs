using System;
using System.Windows.Controls;

namespace StoreFlow.Desktop.Views
{
    public partial class DevisView : UserControl
    {
        public DevisView()
        {
            InitializeComponent();
            Unloaded += (_, _) =>
            {
                if (DataContext is IDisposable disposable)
                    disposable.Dispose();
            };
        }
    }
}
