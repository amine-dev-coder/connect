using System.Windows.Controls;

namespace StoreFlow.Desktop.Views
{
    /// <summary>
    /// Logique d'interaction pour VentesHistoriqueView.xaml
    /// Cette vue est liée à VentesHistoriqueViewModel via les DataTemplates de MainWindow.
    /// Elle ne contient aucune logique métier (MVVM Strict).
    /// </summary>
    public partial class VentesHistoriqueView : UserControl
    {
        public VentesHistoriqueView()
        {
            InitializeComponent();
        }
    }
}
