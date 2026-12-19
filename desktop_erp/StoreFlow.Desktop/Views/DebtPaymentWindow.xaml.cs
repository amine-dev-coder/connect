using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using StoreFlow.Desktop.Models;

namespace StoreFlow.Desktop.Views
{
    public partial class DebtPaymentWindow : Window
    {
        private readonly bool _isClientContext;
        private readonly decimal _currentDebt;
        private readonly OpenInvoiceItemDto? _targetInvoice;
        private readonly List<ExpenseRegisterOptionDto> _registers;
        private bool _isReady;

        public decimal PaymentAmount { get; private set; }
        public string PaymentMethod { get; private set; } = "Espèces";
        public string Notes { get; private set; } = string.Empty;
        public Guid? SelectedRegisterId { get; private set; }
        public bool PrintReceipt { get; private set; } = true;

        public DebtPaymentWindow(
            DebtorWorkspaceItemDto party,
            bool isClientContext,
            List<ExpenseRegisterOptionDto> openRegisters,
            OpenInvoiceItemDto? targetInvoice = null)
        {
            InitializeComponent();
            _isClientContext = isClientContext;
            _currentDebt = party.TotalDebt;
            _targetInvoice = targetInvoice;
            _registers = openRegisters ?? new List<ExpenseRegisterOptionDto>();

            bool isExclusive = targetInvoice != null;
            Title = isExclusive
                ? $"Paiement Exclusif — {targetInvoice!.DocRef}"
                : (isClientContext ? "Encaisser une créance client" : "Régler une dette fournisseur");

            TitleText.Text = isExclusive
                ? $"Paiement Exclusif ({targetInvoice!.DocRef})"
                : (isClientContext ? "Encaisser une créance" : "Régler une dette fournisseur");

            ModeBadgeText.Text = isExclusive ? "EXCLUSIF (PE)" : "ALLOCATION FIFO";
            SubtitleText.Text = isExclusive
                ? "Ce règlement s'imputera uniquement sur la facture sélectionnée, sans modifier les autres factures."
                : (isClientContext
                    ? "L'encaissement sera alloué en priorité sur les factures clients impayées les plus anciennes (FIFO)."
                    : "Le règlement sera alloué en priorité sur les achats fournisseurs impayés les plus anciens (FIFO).");

            PartyText.Text = $"{(isClientContext ? "Client" : "Fournisseur")} : {party.Name}";
            TargetInvoiceText.Text = isExclusive
                ? $"Facture cible : {targetInvoice!.DocRef} • Reste : {targetInvoice.RemainingAmount:N2} DA"
                : $"{party.OpenInvoicesCount} facture(s) ouverte(s) • Retard max : {party.MaxAgeDays} j";

            decimal referenceBalance = isExclusive ? targetInvoice!.RemainingAmount : Math.Max(0m, _currentDebt);
            BalanceLabelText.Text = isExclusive ? "Reste facture" : "Solde actuel";
            CurrentDebtText.Text = $"{(isExclusive ? targetInvoice!.RemainingAmount : _currentDebt):N2} DA";
            CurrentDebtText.Foreground = (_currentDebt < 0 && !isExclusive)
                ? new SolidColorBrush((Color)ColorConverter.ConvertFromString("#047857"))
                : new SolidColorBrush((Color)ColorConverter.ConvertFromString("#DC2626"));

            ConfirmBtn.Content = isClientContext ? "✓ Confirmer l'encaissement" : "✓ Confirmer le règlement";
            ConfirmBtn.Background = new SolidColorBrush((Color)ColorConverter.ConvertFromString(isClientContext ? "#059669" : "#2563EB"));

            RegisterComboBox.ItemsSource = _registers.Select(r => new RegisterDisplayItem(r)).ToList();
            RegisterComboBox.DisplayMemberPath = nameof(RegisterDisplayItem.Label);
            if (RegisterComboBox.Items.Count > 0)
            {
                RegisterComboBox.SelectedIndex = 0;
            }

            if (isExclusive)
            {
                PrintReceiptCheckBox.Visibility = Visibility.Visible;
                PrintReceiptCheckBox.IsChecked = true;
                NotesTextBox.Text = $"Paiement exclusif {targetInvoice!.DocRef}";
            }

            _isReady = true;
            AmountTextBox.Text = referenceBalance > 0 ? referenceBalance.ToString("0.##", CultureInfo.InvariantCulture) : string.Empty;
            UpdateRegisterVisibility();
            UpdatePreview();
        }

        private decimal BaseCapAmount => _targetInvoice != null ? _targetInvoice.RemainingAmount : Math.Max(0m, _currentDebt);

        private void HalfFillBtn_Click(object sender, RoutedEventArgs e)
        {
            var half = Math.Round(BaseCapAmount / 2m, 2);
            AmountTextBox.Text = half.ToString("0.##", CultureInfo.InvariantCulture);
        }

        private void FullFillBtn_Click(object sender, RoutedEventArgs e)
        {
            AmountTextBox.Text = Math.Round(BaseCapAmount, 2).ToString("0.##", CultureInfo.InvariantCulture);
        }

        private void AmountTextBox_TextChanged(object sender, TextChangedEventArgs e)
        {
            if (!_isReady) return;
            UpdatePreview();
        }

        private void PaymentMethodComboBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (!_isReady) return;
            UpdateRegisterVisibility();
        }

        private void UpdateRegisterVisibility()
        {
            bool isCash = IsCashSelected();
            RegisterPanel.Visibility = isCash ? Visibility.Visible : Visibility.Collapsed;

            if (isCash && _registers.Count == 0)
            {
                RegisterWarningText.Text = "Aucune caisse ouverte disponible. Veuillez ouvrir une caisse ou choisir Virement / Chèque.";
                RegisterWarningText.Visibility = Visibility.Visible;
            }
            else
            {
                RegisterWarningText.Visibility = Visibility.Collapsed;
            }
        }

        private bool IsCashSelected()
        {
            var item = PaymentMethodComboBox.SelectedItem as ComboBoxItem;
            var tag = item?.Tag?.ToString() ?? string.Empty;
            return tag.Equals("Espèces", StringComparison.OrdinalIgnoreCase) ||
                   tag.Equals("cash", StringComparison.OrdinalIgnoreCase);
        }

        private void UpdatePreview()
        {
            if (!TryParseAmount(AmountTextBox.Text, out var parsed) || parsed < 0)
            {
                EstimatedBalanceText.Text = $"{_currentDebt:N2} DA";
                OverpaymentWarningBorder.Visibility = Visibility.Collapsed;
                return;
            }

            decimal newDebt = Math.Round(_currentDebt - parsed, 2);
            EstimatedBalanceText.Text = $"{newDebt:N2} DA";
            EstimatedBalanceText.Foreground = newDebt < 0
                ? new SolidColorBrush((Color)ColorConverter.ConvertFromString("#047857"))
                : new SolidColorBrush((Color)ColorConverter.ConvertFromString("#0F172A"));

            if (_targetInvoice == null && parsed > Math.Max(0m, _currentDebt) && parsed > 0m)
            {
                decimal surplus = Math.Round(parsed - Math.Max(0m, _currentDebt), 2);
                OverpaymentWarningText.Text = _isClientContext
                    ? $"Attention : ce montant dépasse la créance de {surplus:N2} DA. Le solde client deviendra négatif (avance client : {Math.Abs(newDebt):N2} DA)."
                    : $"Attention : ce montant dépasse la dette de {surplus:N2} DA. Le solde fournisseur deviendra négatif (avance fournisseur : {Math.Abs(newDebt):N2} DA).";
                OverpaymentWarningBorder.Visibility = Visibility.Visible;
            }
            else if (_targetInvoice != null && parsed > _targetInvoice.RemainingAmount)
            {
                OverpaymentWarningText.Text = $"Le paiement exclusif ne peut pas dépasser le reste à payer de cette facture ({_targetInvoice.RemainingAmount:N2} DA).";
                OverpaymentWarningBorder.Visibility = Visibility.Visible;
            }
            else
            {
                OverpaymentWarningBorder.Visibility = Visibility.Collapsed;
            }
        }

        private static bool TryParseAmount(string? raw, out decimal amount)
        {
            amount = 0m;
            if (string.IsNullOrWhiteSpace(raw)) return false;
            var normalized = raw.Trim().Replace(" ", "").Replace(",", ".");
            return decimal.TryParse(normalized, NumberStyles.Number, CultureInfo.InvariantCulture, out amount);
        }

        private void ConfirmButton_Click(object sender, RoutedEventArgs e)
        {
            if (!TryParseAmount(AmountTextBox.Text, out decimal amount) || amount <= 0m)
            {
                MessageBox.Show("Veuillez entrer un montant valide supérieur à 0.", "Montant invalide", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            amount = Math.Round(amount, 2);

            if (_targetInvoice != null && amount > _targetInvoice.RemainingAmount)
            {
                MessageBox.Show(
                    $"Le paiement exclusif ({amount:N2} DA) dépasse le reste à payer de {_targetInvoice.DocRef} ({_targetInvoice.RemainingAmount:N2} DA).",
                    "Plafond dépassé", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            // Overpayment / advance credit rule: warn clearly and ask confirmation (never silently allow or hard-block)
            if (_targetInvoice == null && amount > Math.Max(0m, _currentDebt))
            {
                decimal newDebt = Math.Round(_currentDebt - amount, 2);
                var ask = MessageBox.Show(
                    $"Le montant saisi ({amount:N2} DA) est supérieur à la dette actuelle ({Math.Max(0m, _currentDebt):N2} DA).\n\n" +
                    $"Confirmer la création d'une avance / crédit de {Math.Abs(newDebt):N2} DA sur le compte ?",
                    "Confirmation d'avance / crédit",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Warning);

                if (ask != MessageBoxResult.Yes) return;
            }

            Guid? registerId = null;
            if (IsCashSelected())
            {
                if (RegisterComboBox.SelectedItem is not RegisterDisplayItem selectedReg)
                {
                    MessageBox.Show("Veuillez sélectionner une caisse ouverte.", "Caisse requise", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }

                if (!_isClientContext && selectedReg.Register.CurrentBalance < amount)
                {
                    MessageBox.Show(
                        $"Solde insuffisant dans « {selectedReg.Register.ShortLabel} » ({selectedReg.Register.CurrentBalance:N2} DA) pour payer {amount:N2} DA.",
                        "Solde Caisse Insuffisant", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }

                registerId = selectedReg.Register.Id;
            }

            var selectedMethod = PaymentMethodComboBox.SelectedItem as ComboBoxItem;
            PaymentAmount = amount;
            PaymentMethod = selectedMethod?.Tag?.ToString() ?? "Espèces";
            Notes = NotesTextBox.Text?.Trim() ?? string.Empty;
            SelectedRegisterId = registerId;
            PrintReceipt = PrintReceiptCheckBox.IsChecked == true;

            DialogResult = true;
            Close();
        }

        private void CancelButton_Click(object sender, RoutedEventArgs e)
        {
            DialogResult = false;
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
