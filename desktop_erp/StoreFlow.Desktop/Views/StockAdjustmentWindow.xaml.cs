using System;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.Views
{
    public partial class StockAdjustmentWindow : Window
    {
        private readonly InventoryValueBreakdown _product;
        private readonly IInventoryService _inventoryService;
        private readonly int _currentStock;
        private decimal _positiveFifoStock;
        private bool _positiveFifoLoaded;

        public StockAdjustmentWindow(InventoryValueBreakdown product, IInventoryService inventoryService)
        {
            InitializeComponent();
            _product = product;
            _inventoryService = inventoryService;
            _currentStock = (int)Math.Round(product.Quantity);
            _positiveFifoStock = Math.Max(0m, product.Quantity);

            TxtProductName.Text = $"{product.ProductName}" +
                (string.IsNullOrWhiteSpace(product.Reference) ? "" : $"  •  Réf: {product.Reference}");
            TxtUnitCost.Text = product.AverageCost.ToString("F2", CultureInfo.InvariantCulture);

            TxtCurrentStock.Text = $"{_currentStock} u";
            TxtCurrentStock.Foreground = _currentStock <= 0
                ? new SolidColorBrush((Color)ColorConverter.ConvertFromString("#DC2626"))
                : new SolidColorBrush((Color)ColorConverter.ConvertFromString("#059669"));

            Loaded += async (_, _) =>
            {
                _positiveFifoStock = await _inventoryService.GetPositiveFifoStockAsync(_product.ProductId, Math.Max(0m, _product.Quantity));
                _positiveFifoLoaded = true;
                UpdatePreview();
            };

            UpdatePreview();
        }

        private bool IsAddition => CmbAdjustmentType?.SelectedIndex == 0;

        private void CmbAdjustmentType_SelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (PanelUnitCost != null && CmbAdjustmentType != null)
            {
                PanelUnitCost.Visibility = IsAddition ? Visibility.Visible : Visibility.Collapsed;
            }
            UpdatePreview();
        }

        private void Input_TextChanged(object sender, TextChangedEventArgs e)
        {
            UpdatePreview();
        }

        private void TxtQuantity_PreviewTextInput(object sender, TextCompositionEventArgs e)
        {
            e.Handled = string.IsNullOrEmpty(e.Text) || !e.Text.All(char.IsDigit);
        }

        private void TxtQuantity_Pasting(object sender, DataObjectPastingEventArgs e)
        {
            if (e.DataObject.GetDataPresent(typeof(string)))
            {
                var pasted = (string)e.DataObject.GetData(typeof(string));
                if (string.IsNullOrWhiteSpace(pasted) || !pasted.Trim().All(char.IsDigit))
                {
                    e.CancelCommand();
                }
            }
            else
            {
                e.CancelCommand();
            }
        }

        private void QuickReason_Click(object sender, RoutedEventArgs e)
        {
            if (sender is Button btn && btn.Content is string reason)
            {
                TxtReason.Text = reason;
                PanelError.Visibility = Visibility.Collapsed;
            }
        }

        private void UpdatePreview()
        {
            if (TxtNewStock == null || PanelDeficitWarning == null || PanelZeroCostWarning == null)
                return;

            int.TryParse(TxtQuantity.Text?.Trim(), out int qty);
            int delta = IsAddition ? qty : -qty;
            int newStock = _currentStock + delta;

            TxtNewStock.Text = $"{newStock} u";
            TxtNewStock.Foreground = newStock <= 0
                ? new SolidColorBrush((Color)ColorConverter.ConvertFromString("#DC2626"))
                : new SolidColorBrush((Color)ColorConverter.ConvertFromString("#4F46E5"));

            if (IsAddition && _currentStock < 0 && qty > 0)
            {
                TxtDeficitWarning.Text =
                    $"Déficit FIFO actif ({Math.Abs(_currentStock)} u) : cet ajout comblera d'abord le déficit et enregistrera l'ajustement COGS.";
                PanelDeficitWarning.Visibility = Visibility.Visible;
            }
            else
            {
                PanelDeficitWarning.Visibility = Visibility.Collapsed;
            }

            if (IsAddition && qty > 0)
            {
                var normalizedCost = (TxtUnitCost.Text ?? string.Empty).Trim().Replace(',', '.');
                bool validCost = decimal.TryParse(normalizedCost, NumberStyles.Any, CultureInfo.InvariantCulture, out decimal cost);
                PanelZeroCostWarning.Visibility = (!validCost || cost <= 0) ? Visibility.Visible : Visibility.Collapsed;
            }
            else
            {
                PanelZeroCostWarning.Visibility = Visibility.Collapsed;
            }
        }

        private void BtnCancel_Click(object sender, RoutedEventArgs e)
        {
            DialogResult = false;
            Close();
        }

        private async void BtnConfirm_Click(object sender, RoutedEventArgs e)
        {
            PanelError.Visibility = Visibility.Collapsed;

            if (!int.TryParse(TxtQuantity.Text?.Trim(), out int qty) || qty <= 0)
            {
                ShowError("Veuillez entrer une quantité entière valide supérieure à 0.");
                return;
            }

            decimal unitCost = 0;
            if (IsAddition)
            {
                var normalizedCost = (TxtUnitCost.Text ?? string.Empty).Trim().Replace(',', '.');
                if (!decimal.TryParse(normalizedCost, NumberStyles.Any, CultureInfo.InvariantCulture, out unitCost) || unitCost < 0)
                {
                    ShowError("Veuillez entrer un coût unitaire valide (0 ou positif).");
                    return;
                }

                if (unitCost == 0)
                {
                    var zeroConfirm = MessageBox.Show(
                        "Le coût unitaire est de 0,00 DA.\nCela enregistrera un lot gratuit et faussera la valorisation FIFO.\n\nContinuer quand même ?",
                        "Coût unitaire à 0 DA",
                        MessageBoxButton.YesNo,
                        MessageBoxImage.Warning);
                    if (zeroConfirm != MessageBoxResult.Yes) return;
                }
            }
            else
            {
                if (!_positiveFifoLoaded)
                {
                    _positiveFifoStock = await _inventoryService.GetPositiveFifoStockAsync(_product.ProductId, Math.Max(0m, _product.Quantity));
                    _positiveFifoLoaded = true;
                }

                if (qty > _positiveFifoStock)
                {
                    ShowError($"Impossible de déduire {qty} u (stock FIFO positif disponible : {_positiveFifoStock:N0} u).");
                    return;
                }
            }

            if (string.IsNullOrWhiteSpace(TxtReason.Text))
            {
                ShowError("Le motif / raison est obligatoire.");
                return;
            }

            decimal adjustmentQty = IsAddition ? qty : -qty;

            var supabaseClient = App.AppHost?.Services.GetService(typeof(SupabaseService)) as SupabaseService;
            string? userIdStr = supabaseClient?.Client?.Auth?.CurrentUser?.Id;

            if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out Guid driverId))
            {
                ShowError("Impossible d'identifier l'utilisateur courant.");
                return;
            }

            try
            {
                IsEnabled = false;
                BtnConfirm.Content = "Enregistrement...";

                var (success, message) = await _inventoryService.ProcessStockAdjustmentAsync(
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
                    ShowError(message);
                }
            }
            catch (Exception ex)
            {
                ShowError($"Erreur : {ex.Message}");
            }
            finally
            {
                BtnConfirm.Content = "Confirmer l'ajustement";
                IsEnabled = true;
            }
        }

        private void ShowError(string message)
        {
            TxtError.Text = message;
            PanelError.Visibility = Visibility.Visible;
        }
    }
}
