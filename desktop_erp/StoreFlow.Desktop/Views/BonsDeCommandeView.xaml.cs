using System;
using System.Windows.Controls;

namespace StoreFlow.Desktop.Views
{
    public partial class BonsDeCommandeView : UserControl
    {
        public BonsDeCommandeView()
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
