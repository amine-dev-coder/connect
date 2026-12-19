using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Views
{
    public partial class AvoirValidateDialog : Window
    {
        private readonly bool _isClientAvoir;
        private readonly decimal _amount;
        private readonly List<ExpenseRegisterOptionDto> _registers;

        public bool ApplyToDebt { get; private set; } = true;
        public string? SelectedRegisterId { get; private set; }
        public string? Notes { get; private set; }

        public AvoirValidateDialog(
            PreOrder avoir,
            bool isClientAvoir,
            List<ExpenseRegisterOptionDto> openRegisters)
        {
            InitializeComponent();
            _isClientAvoir = isClientAvoir;
            _amount = avoir.TotalAmount;
            _registers = openRegisters ?? new List<ExpenseRegisterOptionDto>();

            TitleText.Text = $"Valider l'Avoir {avoir.ShortId}";
            SubtitleText.Text = isClientAvoir
                ? "Le stock client sera réintégré en FIFO et le règlement comptable sera enregistré."
                : "Le stock fournisseur sera déduit en FIFO et le règlement comptable sera enregistré.";
            PartyText.Text = $"{(isClientAvoir ? "Client" : "Fournisseur")} : {avoir.PartyName ?? "Inconnu"}";
            OriginText.Text = $"Origine : {avoir.DisplayFactureOrigine}";
            AmountText.Text = $"{avoir.TotalAmount:N2} DA";
            NotesBox.Text = avoir.Notes ?? string.Empty;

            RegisterComboBox.ItemsSource = _registers.Select(r => new RegisterDisplayItem(r)).ToList();
            RegisterComboBox.DisplayMemberPath = nameof(RegisterDisplayItem.Label);

            if (!string.IsNullOrWhiteSpace(avoir.CashRegisterId))
            {
                var match = RegisterComboBox.Items.OfType<RegisterDisplayItem>()
                    .FirstOrDefault(x => string.Equals(x.Register.Id.ToString(), avoir.CashRegisterId, StringComparison.OrdinalIgnoreCase));
                if (match != null) RegisterComboBox.SelectedItem = match;
            }
            if (RegisterComboBox.SelectedItem == null && RegisterComboBox.Items.Count > 0)
            {
                RegisterComboBox.SelectedIndex = 0;
            }

            if (string.Equals(avoir.SettlementMode, "cash", StringComparison.OrdinalIgnoreCase))
            {
                CashRadio.IsChecked = true;
            }
            else
            {
                DebtRadio.IsChecked = true;
            }

            UpdateRegisterVisibility();
        }

        private void ModeRadio_Changed(object sender, RoutedEventArgs e)
        {
            UpdateRegisterVisibility();
        }

        private void UpdateRegisterVisibility()
        {
            if (RegisterPanel == null) return;
            bool isCash = CashRadio.IsChecked == true;
            RegisterPanel.Visibility = isCash ? Visibility.Visible : Visibility.Collapsed;

            if (isCash && _registers.Count == 0)
            {
                RegisterWarningText.Text = "Aucune caisse ouverte disponible. Veuillez ouvrir une caisse ou choisir Imputation sur Dette.";
                RegisterWarningText.Visibility = Visibility.Visible;
            }
            else
            {
                RegisterWarningText.Visibility = Visibility.Collapsed;
            }
        }

        private void CancelBtn_Click(object sender, RoutedEventArgs e)
        {
            DialogResult = false;
            Close();
        }

        private void ConfirmBtn_Click(object sender, RoutedEventArgs e)
        {
            bool applyToDebt = DebtRadio.IsChecked == true;
            string? registerId = null;

            if (!applyToDebt)
            {
                if (RegisterComboBox.SelectedItem is not RegisterDisplayItem selected)
                {
                    MessageBox.Show("Veuillez sélectionner une caisse ouverte.", "Caisse requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }

                if (_isClientAvoir && selected.Register.CurrentBalance < _amount)
                {
                    MessageBox.Show(
                        $"Solde insuffisant dans « {selected.Register.ShortLabel} » ({selected.Register.CurrentBalance:N2} DA) pour rembourser {_amount:N2} DA.",
                        "Solde Caisse Insuffisant", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }

                registerId = selected.Register.Id.ToString();
            }

            ApplyToDebt = applyToDebt;
            SelectedRegisterId = registerId;
            Notes = NotesBox.Text;
            DialogResult = true;
            Close();
        }

        private sealed class RegisterDisplayItem
        {
            public ExpenseRegisterOptionDto Register { get; }
            public string Label => $"{Register.ShortLabel} — Solde : {Register.CurrentBalance:N2} DA";
            public RegisterDisplayItem(ExpenseRegisterOptionDto register) => Register = register;
        }
    }
}
