using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class ConvertPreOrderViewModel : ObservableObject
    {
        private readonly IPreOrderService _preOrderService;
        private readonly PreOrder _preOrder;
        private readonly List<Product> _products;

        public event EventHandler<PreOrderConvertResult>? ConversionSucceeded;
        public event EventHandler? CancelRequested;

        public ObservableCollection<string> PaymentMethods { get; } = new()
        {
            "Espèces",
            "Chèque",
            "Virement Bancaire"
        };

        public ObservableCollection<ExpenseRegisterOptionDto> OpenRegisters { get; } = new();

        [ObservableProperty] private ExpenseRegisterOptionDto? _selectedRegister;
        [ObservableProperty] private string _paymentMethod = "Espèces";
        [ObservableProperty] private decimal _amountPaid;
        [ObservableProperty] private string _amountPaidText = "0";
        [ObservableProperty] private string _notes = string.Empty;
        [ObservableProperty] private bool _isLoading;
        [ObservableProperty] private string _errorMessage = string.Empty;

        public bool IsDevis => string.Equals(_preOrder.Type, "devis", StringComparison.OrdinalIgnoreCase);
        public string DocRef => _preOrder.ShortId;
        public string WindowTitle => IsDevis
            ? $"Convertir {DocRef} → Facture de Vente"
            : $"Convertir {DocRef} → Bon d'Achat";
        public string PartyRoleLabel => IsDevis ? "Client" : "Fournisseur";
        public string PartyName => _preOrder.PartyName ?? "Inconnu";
        public string DocStatus => _preOrder.Status ?? "Brouillon";
        public decimal TotalAmount => Math.Round(_preOrder.TotalAmount, 2);
        public decimal PartyCurrentDebt => Math.Round(_preOrder.PartyDebt, 2);
        public decimal RemainingInvoice => Math.Round(Math.Max(0m, TotalAmount - AmountPaid), 2);
        public decimal ProjectedTotalDebt => Math.Round(PartyCurrentDebt + (TotalAmount - AmountPaid), 2);

        public bool IsRefusedOrCancelled => _preOrder.Status is "Refusé" or "Annulé";
        public string RefusedWarningText => $"Ce document est au statut « {DocStatus} ». Confirmer la conversion créera tout de même la pièce définitive.";

        public List<string> StockWarnings { get; } = new();
        public bool HasStockWarnings => StockWarnings.Count > 0;
        public string StockWarningSummary => string.Join("\n", StockWarnings.Take(6))
            + (StockWarnings.Count > 6 ? $"\n... et {StockWarnings.Count - 6} autre(s) article(s)" : string.Empty);

        public bool IsCashRegisterRequired => AmountPaid > 0m && string.Equals(PaymentMethod, "Espèces", StringComparison.OrdinalIgnoreCase);
        public bool HasInsufficientBalance => !IsDevis && IsCashRegisterRequired && SelectedRegister != null && AmountPaid > SelectedRegister.CurrentBalance;
        public string RegisterHint => SelectedRegister == null
            ? "Aucune caisse ouverte trouvée."
            : HasInsufficientBalance
                ? $"⚠ Solde insuffisant ({SelectedRegister.CurrentBalance:N2} DA dispo pour {AmountPaid:N2} DA)."
                : $"Solde disponible : {SelectedRegister.CurrentBalance:N2} DA";

        public string ConfirmButtonLabel => IsDevis ? "✓ Confirmer Vente & Facturer" : "✓ Confirmer Achat & Réceptionner";

        public ConvertPreOrderViewModel(
            IPreOrderService preOrderService,
            PreOrder preOrder,
            List<PreOrderItem> items,
            List<Product> products,
            List<ExpenseRegisterOptionDto> openRegisters)
        {
            _preOrderService = preOrderService;
            _preOrder = preOrder;
            _products = products ?? new List<Product>();

            foreach (var r in openRegisters ?? new List<ExpenseRegisterOptionDto>())
                OpenRegisters.Add(r);

            SelectedRegister = OpenRegisters.FirstOrDefault(r => string.Equals(r.Type, "admin", StringComparison.OrdinalIgnoreCase))
                               ?? OpenRegisters.FirstOrDefault();

            if (IsDevis && items != null && _products.Count > 0)
            {
                var prodMap = _products.ToDictionary(p => p.Id.ToString(), p => p);
                foreach (var it in items)
                {
                    if (!string.IsNullOrEmpty(it.ProductId) && prodMap.TryGetValue(it.ProductId, out var prod))
                    {
                        int avail = prod.StockActuel ?? 0;
                        if (it.Quantity > avail)
                        {
                            StockWarnings.Add($"• {it.ProductName} : demandé {it.Quantity:N0} u > stock disponible {avail} u");
                        }
                    }
                }
            }
        }

        partial void OnAmountPaidTextChanged(string value)
        {
            if (TryParseDecimal(value, out decimal parsed))
            {
                if (parsed < 0m) parsed = 0m;
                AmountPaid = Math.Round(parsed, 2);
            }
            else if (string.IsNullOrWhiteSpace(value))
            {
                AmountPaid = 0m;
            }
            NotifyDynamic();
        }

        partial void OnPaymentMethodChanged(string value) => NotifyDynamic();
        partial void OnSelectedRegisterChanged(ExpenseRegisterOptionDto? value) => NotifyDynamic();

        private void NotifyDynamic()
        {
            OnPropertyChanged(nameof(RemainingInvoice));
            OnPropertyChanged(nameof(ProjectedTotalDebt));
            OnPropertyChanged(nameof(IsCashRegisterRequired));
            OnPropertyChanged(nameof(HasInsufficientBalance));
            OnPropertyChanged(nameof(RegisterHint));
        }

        [RelayCommand]
        private void PayFull()
        {
            AmountPaidText = TotalAmount.ToString("0.##", CultureInfo.CurrentCulture);
        }

        [RelayCommand]
        private void PayZero()
        {
            AmountPaidText = "0";
        }

        [RelayCommand]
        private async Task ConfirmAsync()
        {
            if (IsLoading) return;
            ErrorMessage = string.Empty;

            if (!Guid.TryParse(_preOrder.Id, out var docGuid))
            {
                ErrorMessage = "Identifiant de document invalide.";
                return;
            }

            if (AmountPaid < 0m)
            {
                ErrorMessage = "Le montant payé ne peut pas être négatif.";
                return;
            }

            decimal maxDue = Math.Round(PartyCurrentDebt + TotalAmount, 2);
            if (AmountPaid > maxDue)
            {
                ErrorMessage = $"Le montant payé ({AmountPaid:N2} DA) dépasse le total dû ({maxDue:N2} DA).";
                return;
            }

            if (IsCashRegisterRequired)
            {
                if (SelectedRegister == null || !SelectedRegister.Id.HasValue)
                {
                    ErrorMessage = "Aucune caisse ouverte disponible pour ce règlement en espèces.";
                    return;
                }
                if (HasInsufficientBalance)
                {
                    ErrorMessage = $"Solde insuffisant dans « {SelectedRegister.ShortLabel} » ({SelectedRegister.CurrentBalance:N2} DA disponibles).";
                    return;
                }
            }

            IsLoading = true;
            try
            {
                Guid? regId = IsCashRegisterRequired ? SelectedRegister?.Id : null;
                var result = await _preOrderService.ConvertPreOrderAtomicAsync(
                    docGuid,
                    AmountPaid,
                    AmountPaid > 0m ? PaymentMethod : "Non spécifié",
                    regId,
                    notes: Notes,
                    allowRefusedOrCancelled: IsRefusedOrCancelled,
                    clientRequestId: Guid.NewGuid().ToString("N"));

                ConversionSucceeded?.Invoke(this, result);
            }
            catch (Exception ex)
            {
                ErrorMessage = ex.Message;
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private void Cancel()
        {
            CancelRequested?.Invoke(this, EventArgs.Empty);
        }

        private static bool TryParseDecimal(string? raw, out decimal value)
        {
            value = 0m;
            if (string.IsNullOrWhiteSpace(raw)) return false;
            var cleaned = raw.Replace("DA", "", StringComparison.OrdinalIgnoreCase)
                             .Replace(" ", "").Replace("\u00A0", "").Replace(",", ".").Trim();
            return decimal.TryParse(cleaned, NumberStyles.Any, CultureInfo.InvariantCulture, out value);
        }
    }
}
