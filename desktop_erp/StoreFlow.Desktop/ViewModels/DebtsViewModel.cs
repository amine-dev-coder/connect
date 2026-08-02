using System;
using System.Collections.ObjectModel;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Views;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class DebtsViewModel : ObservableObject
    {
        private readonly IDebtService _debtService;
        private readonly ICashRegisterService _cashRegisterService;
        private readonly SupabaseService _supabaseService;

        public DebtsViewModel(IDebtService debtService, ICashRegisterService cashRegisterService, SupabaseService supabaseService)
        {
            _debtService = debtService;
            _cashRegisterService = cashRegisterService;
            _supabaseService = supabaseService;
            Debtors = new ObservableCollection<Profile>();
        }

        [ObservableProperty]
        private bool _isClientContext = true;

        [ObservableProperty]
        private ObservableCollection<Profile> _debtors;

        [ObservableProperty]
        private Profile? _selectedDebtor;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private decimal _totalDebt;

        [RelayCommand]
        public async Task LoadDataAsync()
        {
            IsLoading = true;
            try
            {
                var profiles = await _debtService.GetDebtorsAsync(IsClientContext);
                Debtors.Clear();
                decimal total = 0;
                foreach (var p in profiles)
                {
                    Debtors.Add(p);
                    total += p.TotalDebt ?? 0;
                }
                TotalDebt = total;
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand]
        private async Task OpenPaymentDialogAsync()
        {
            if (SelectedDebtor == null)
            {
                MessageBox.Show("Veuillez sélectionner un profil d'abord.", "Attention", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }

            var dialog = new DebtPaymentWindow();
            dialog.DataContext = new
            {
                Title = $"Paiement de dette: {SelectedDebtor.Name}",
                Amount = SelectedDebtor.TotalDebt ?? 0,
                IsCustomer = IsClientContext
            };

            if (dialog.ShowDialog() == true)
            {
                decimal amount = dialog.PaymentAmount;
                string paymentMethod = dialog.PaymentMethod;
                string notes = dialog.Notes;

                await ProcessPaymentAsync(amount, paymentMethod, notes);
            }
        }

        private async Task ProcessPaymentAsync(decimal amount, string paymentMethod, string notes)
        {
            if (SelectedDebtor == null) return;
            IsLoading = true;
            try
            {
                var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                if (userId == null)
                {
                    MessageBox.Show("Utilisateur non authentifié.", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                    return;
                }

                if (paymentMethod == "cash")
                {
                    var register = await _cashRegisterService.GetMyOpenRegisterAsync();
                    if (register != null)
                    {
                        var transaction = new CashTransaction
                        {
                            RegisterId = register.Id,
                            Amount = amount,
                            IsInflow = IsClientContext,
                            Category = "debt_payment",
                            Title = $"Paiement {(IsClientContext ? "client" : "fournisseur")} - {SelectedDebtor.Name}",
                            CreatedAt = DateTime.UtcNow,
                            Timestamp = DateTime.UtcNow
                        };
                        await _supabaseService.Client.From<CashTransaction>().Insert(transaction);

                        register.CurrentBalance += (IsClientContext ? amount : -amount);
                        await register.Update<CashRegister>();
                    }
                    else
                    {
                        MessageBox.Show("Avertissement: Aucune caisse ouverte. Le paiement a été enregistré, mais la caisse n'a pas été mise à jour.", "Avertissement", MessageBoxButton.OK, MessageBoxImage.Warning);
                    }
                }

                var (success, message) = await _debtService.ProcessPaymentAllocationAsync(
                    SelectedDebtor.Id,
                    IsClientContext ? "customer" : "supplier",
                    amount,
                    paymentMethod,
                    notes,
                    userId
                );

                if (success)
                {
                    MessageBox.Show("Paiement effectué avec succès.", "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
                    await LoadDataAsync();
                }
                else
                {
                    MessageBox.Show($"Erreur lors du paiement: {message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Erreur: {ex.Message}", "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                IsLoading = false;
            }
        }
    }
}
