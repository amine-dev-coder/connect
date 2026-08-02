using System.Windows;
using System.Windows.Controls;

namespace StoreFlow.Desktop.Views
{
    public partial class DebtPaymentWindow : Window
    {
        public decimal PaymentAmount { get; private set; }
        public string PaymentMethod { get; private set; } = "cash";
        public string Notes { get; private set; } = "";

        public DebtPaymentWindow()
        {
            InitializeComponent();
        }

        private void ConfirmButton_Click(object sender, RoutedEventArgs e)
        {
            if (decimal.TryParse(AmountTextBox.Text, out decimal amount) && amount > 0)
            {
                PaymentAmount = amount;
                
                var selectedMethod = PaymentMethodComboBox.SelectedItem as ComboBoxItem;
                if (selectedMethod != null)
                {
                    PaymentMethod = selectedMethod.Tag.ToString() ?? "cash";
                }
                
                Notes = NotesTextBox.Text;
                
                DialogResult = true;
                Close();
            }
            else
            {
                MessageBox.Show("Veuillez entrer un montant valide supérieur à 0.", "Erreur de saisie", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }

        private void CancelButton_Click(object sender, RoutedEventArgs e)
        {
            DialogResult = false;
            Close();
        }
    }
}
