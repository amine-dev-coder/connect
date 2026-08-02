using System;
using System.Collections.ObjectModel;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class PaymentListViewModel : ObservableObject
    {
        private readonly IPaymentService _paymentService;
        private readonly SupabaseService _supabaseService;
        
        public event EventHandler? CloseRequested;
        public event EventHandler? PaymentsChanged; // Triggered when a payment is cancelled

        [ObservableProperty]
        private ObservableCollection<CashTransaction> _payments = new();

        [ObservableProperty]
        private bool _isLoading;

        private string? _currentTransactionId;

        public PaymentListViewModel(IPaymentService paymentService, SupabaseService supabaseService)
        {
            _paymentService = paymentService;
            _supabaseService = supabaseService;
        }

        public async Task InitializeAsync(string transactionId)
        {
            _currentTransactionId = transactionId;
            await LoadPaymentsAsync();
        }

        private async Task LoadPaymentsAsync()
        {
            if (string.IsNullOrEmpty(_currentTransactionId)) return;
            
            IsLoading = true;
            try
            {
                var payments = await _paymentService.GetPaymentsByTransactionIdAsync(_currentTransactionId);
                Payments = new ObservableCollection<CashTransaction>(payments);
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

        [RelayCommand]
        private void Close()
        {
            CloseRequested?.Invoke(this, EventArgs.Empty);
        }

        [RelayCommand]
        private async Task CancelPayment(CashTransaction payment)
        {
            if (payment == null) return;

            var result = MessageBox.Show($"Voulez-vous vraiment annuler ce paiement de {payment.Amount} DA ? Cette action est irréversible et affectera la dette du client.", "Confirmation d'annulation", MessageBoxButton.YesNo, MessageBoxImage.Warning);
            
            if (result == MessageBoxResult.Yes)
            {
                IsLoading = true;
                try
                {
                    var userId = _supabaseService.Client.Auth.CurrentUser?.Id;
                    var response = await _paymentService.CancelPaymentAsync(payment.Id!, userId!, "Annulation demandée depuis l'interface Devis/Facture.");
                    
                    if (response.Success)
                    {
                        MessageBox.Show(response.Message, "Succès", MessageBoxButton.OK, MessageBoxImage.Information);
                        await LoadPaymentsAsync();
                        PaymentsChanged?.Invoke(this, EventArgs.Empty);
                    }
                    else
                    {
                        MessageBox.Show(response.Message, "Erreur", MessageBoxButton.OK, MessageBoxImage.Error);
                    }
                }
                finally
                {
                    IsLoading = false;
                }
            }
        }
    }
}
