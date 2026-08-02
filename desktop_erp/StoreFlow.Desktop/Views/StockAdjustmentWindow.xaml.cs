using System;
using System.Windows;
using System.Windows.Controls;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using Supabase;

namespace StoreFlow.Desktop.Views
{
    public partial class StockAdjustmentWindow : Window
    {
        private readonly InventoryValueBreakdown _product;
        private readonly IInventoryService _inventoryService;

        public StockAdjustmentWindow(InventoryValueBreakdown product, IInventoryService inventoryService)
        {
            InitializeComponent();
            _product = product;
            _inventoryService = inventoryService;

            TxtProductName.Text = $"{product.ProductName} (Stock actuel: {product.Quantity})";
            TxtUnitCost.Text = product.AverageCost.ToString("F2");
        }

        private void CmbAdjustmentType_SelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (PanelUnitCost != null && CmbAdjustmentType != null)
            {
                if (CmbAdjustmentType.SelectedIndex == 1) // Sortie
                {
                    PanelUnitCost.Visibility = Visibility.Collapsed;
                }
                else
                {
                    PanelUnitCost.Visibility = Visibility.Visible;
                }
            }
        }

        private void BtnCancel_Click(object sender, RoutedEventArgs e)
        {
            DialogResult = false;
            Close();
        }

        private async void BtnConfirm_Click(object sender, RoutedEventArgs e)
        {
            TxtError.Visibility = Visibility.Collapsed;

            if (!decimal.TryParse(TxtQuantity.Text, out decimal qty) || qty <= 0)
            {
                ShowError("Veuillez entrer une quantité valide supérieure à 0.");
                return;
            }

            decimal unitCost = 0;
            if (CmbAdjustmentType.SelectedIndex == 0) // Ajout
            {
                if (!decimal.TryParse(TxtUnitCost.Text, out unitCost) || unitCost < 0)
                {
                    ShowError("Veuillez entrer un coût unitaire valide.");
                    return;
                }
            }

            if (string.IsNullOrWhiteSpace(TxtReason.Text))
            {
                ShowError("Veuillez entrer un motif.");
                return;
            }

            decimal adjustmentQty = CmbAdjustmentType.SelectedIndex == 0 ? qty : -qty;

            // Get Current User ID from Supabase
            var supabaseClient = App.AppHost?.Services.GetService(typeof(SupabaseService)) as SupabaseService;
            string userIdStr = supabaseClient?.Client?.Auth?.CurrentUser?.Id;
            
            if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out Guid driverId))
            {
                ShowError("Impossible d'identifier l'utilisateur courant.");
                return;
            }

            try
            {
                IsEnabled = false;
                bool success = await _inventoryService.ProcessStockAdjustmentAsync(
                    _product.ProductId, 
                    adjustmentQty, 
                    unitCost, 
                    TxtReason.Text.Trim(), 
                    driverId);

                if (success)
                {
                    DialogResult = true;
                    Close();
                }
                else
                {
                    ShowError("Une erreur s'est produite lors de l'ajustement du stock.");
                }
            }
            catch (Exception ex)
            {
                ShowError($"Erreur: {ex.Message}");
            }
            finally
            {
                IsEnabled = true;
            }
        }

        private void ShowError(string message)
        {
            TxtError.Text = message;
            TxtError.Visibility = Visibility.Visible;
        }
    }
}
