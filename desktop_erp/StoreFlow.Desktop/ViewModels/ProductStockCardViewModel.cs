using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using ClosedXML.Excel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Views;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class ProductStockCardViewModel : ObservableObject, IDisposable
    {
        private readonly Guid _productId;
        private readonly IProductService _productService;
        private readonly IInventoryService _inventoryService;
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;

        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _searchDebounceCts;
        private bool _suppressFilterReload;
        private List<ProductFifoBatchDto> _allBatches = new();

        public bool HasStockChanged { get; private set; }

        public ProductStockCardViewModel(
            Guid productId,
            Product? previewProduct,
            IProductService productService,
            IInventoryService inventoryService,
            ITransactionService transactionService,
            IPdfGenerationService pdfGenerationService)
        {
            _productId = productId;
            _productService = productService;
            _inventoryService = inventoryService;
            _transactionService = transactionService;
            _pdfGenerationService = pdfGenerationService;

            MovementTypeOptions = new ObservableCollection<string>
            {
                "Tous",
                "Achats",
                "Ventes",
                "Avoirs",
                "Avoirs Clients",
                "Avoirs Fournisseurs",
                "Ajustements"
            };

            if (previewProduct != null)
            {
                ProductInfo = new ProductStockCardProductDto
                {
                    Id = previewProduct.Id,
                    Name = previewProduct.Name ?? "Produit",
                    Reference = previewProduct.Reference,
                    Barcode = previewProduct.Barcode,
                    Brand = previewProduct.Brand,
                    CategoryId = previewProduct.CategoryId,
                    CategoryName = previewProduct.CategoryName ?? "-",
                    PiecesPerCarton = previewProduct.PiecesPerCarton ?? 1,
                    BuyingPrice = previewProduct.BuyingPrice ?? 0m,
                    PricePerUnit = previewProduct.PricePerUnit ?? 0m,
                    PricePerCarton = previewProduct.PricePerCarton ?? 0m,
                    StockActuel = previewProduct.StockActuel ?? 0,
                    StockMinimum = previewProduct.StockMinimum ?? 10,
                    IsActive = previewProduct.IsActive ?? true
                };
            }

            _ = LoadAsync(resetPage: true);
        }

        [ObservableProperty] private ProductStockCardProductDto _productInfo = new();
        [ObservableProperty] private ProductStockCardSummaryDto _summary = new();

        [ObservableProperty] private ObservableCollection<ProductStockMovementDto> _movements = new();
        [ObservableProperty] private ObservableCollection<ProductFifoBatchDto> _fifoBatches = new();
        public ObservableCollection<string> MovementTypeOptions { get; }

        [ObservableProperty] private bool _isBusy;
        [ObservableProperty] private bool _isExporting;
        [ObservableProperty] private string? _errorMessage;
        [ObservableProperty] private string? _infoMessage;

        [ObservableProperty] private int _selectedTabIndex;
        [ObservableProperty] private string _activePreset = "Tout";
        [ObservableProperty] private DateTime? _startDate;
        [ObservableProperty] private DateTime? _endDate;
        [ObservableProperty] private string _selectedMovementType = "Tous";
        [ObservableProperty] private string _searchQuery = string.Empty;
        [ObservableProperty] private bool _includeCancelled;
        [ObservableProperty] private bool _hideDepletedBatches;

        [ObservableProperty] private int _currentPage = 1;
        [ObservableProperty] private int _pageSize = 200;
        [ObservableProperty] private int _totalCount;

        public int TotalPages => Math.Max(1, (int)Math.Ceiling(TotalCount / (double)Math.Max(PageSize, 1)));
        public bool HasPagination => TotalCount > PageSize;
        public bool CanGoPrevPage => CurrentPage > 1;
        public bool CanGoNextPage => CurrentPage < TotalPages;
        public string PageInfoText => TotalCount == 0
            ? "0 mouvement"
            : HasPagination
                ? $"{((CurrentPage - 1) * PageSize) + 1}–{Math.Min(CurrentPage * PageSize, TotalCount)} sur {TotalCount} (Page {CurrentPage} / {TotalPages})"
                : $"{TotalCount} mouvement(s)";

        public bool IsMovementsEmpty => !IsBusy && Movements.Count == 0;
        public bool IsBatchesEmpty => !IsBusy && FifoBatches.Count == 0;
        public bool HasSearchText => !string.IsNullOrWhiteSpace(SearchQuery);
        public bool HasUntrackedDiffWarning => Summary.UntrackedInitialDiff != 0m;
        public bool HasDeficitWarning => Summary.DeficitQty > 0m;

        public string UntrackedDiffText =>
            $"Stock initial / hors-journal détecté : {(Summary.UntrackedInitialDiff >= 0 ? "+" : "")}{Summary.UntrackedInitialDiff:N0} u (intégré comme base du solde cumulé).";

        public string DeficitWarningText =>
            $"Attention : {Summary.DeficitQty:N0} u en déficit FIFO négatif (ventes enregistrées avant réception d'achat).";

        public string SalesMarginSummaryText =>
            $"CA Ventes : {Summary.SalesRevenueTotal:N2} DA  •  Coût FIFO : {Summary.SalesFifoCostTotal:N2} DA  •  Marge : {(Summary.SalesMarginTotal >= 0 ? "+" : "")}{Summary.SalesMarginTotal:N2} DA";

        public bool IsPresetAll => ActivePreset == "Tout";
        public bool IsPresetToday => ActivePreset == "Aujourd'hui";
        public bool IsPreset7Days => ActivePreset == "7J";
        public bool IsPresetThisMonth => ActivePreset == "Ce Mois";
        public bool IsPresetLastMonth => ActivePreset == "Mois Dernier";

        partial void OnActivePresetChanged(string value)
        {
            OnPropertyChanged(nameof(IsPresetAll));
            OnPropertyChanged(nameof(IsPresetToday));
            OnPropertyChanged(nameof(IsPreset7Days));
            OnPropertyChanged(nameof(IsPresetThisMonth));
            OnPropertyChanged(nameof(IsPresetLastMonth));
        }

        partial void OnStartDateChanged(DateTime? value)
        {
            if (_suppressFilterReload) return;
            ActivePreset = (StartDate == null && EndDate == null) ? "Tout" : "Personnalisé";
            _ = LoadAsync(resetPage: true);
        }

        partial void OnEndDateChanged(DateTime? value)
        {
            if (_suppressFilterReload) return;
            ActivePreset = (StartDate == null && EndDate == null) ? "Tout" : "Personnalisé";
            _ = LoadAsync(resetPage: true);
        }

        partial void OnSelectedMovementTypeChanged(string value)
        {
            if (_suppressFilterReload) return;
            _ = LoadAsync(resetPage: true);
        }

        partial void OnIncludeCancelledChanged(bool value)
        {
            if (_suppressFilterReload) return;
            _ = LoadAsync(resetPage: true);
        }

        partial void OnHideDepletedBatchesChanged(bool value)
        {
            ApplyBatchFilter();
        }

        partial void OnSearchQueryChanged(string value)
        {
            OnPropertyChanged(nameof(HasSearchText));
            if (_suppressFilterReload) return;

            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            var cts = new CancellationTokenSource();
            _searchDebounceCts = cts;

            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(300, cts.Token);
                    await Application.Current.Dispatcher.InvokeAsync(async () =>
                    {
                        if (!cts.IsCancellationRequested)
                            await LoadAsync(resetPage: true);
                    });
                }
                catch (OperationCanceledException) { }
            });
        }

        [RelayCommand]
        private void SetDatePreset(string? preset)
        {
            var chosen = string.IsNullOrWhiteSpace(preset) ? "Tout" : preset;
            var today = DateTime.Today;

            _suppressFilterReload = true;
            try
            {
                ActivePreset = chosen;
                switch (chosen)
                {
                    case "Aujourd'hui":
                        StartDate = today;
                        EndDate = today;
                        break;
                    case "7J":
                        StartDate = today.AddDays(-6);
                        EndDate = today;
                        break;
                    case "Ce Mois":
                        StartDate = new DateTime(today.Year, today.Month, 1);
                        EndDate = today;
                        break;
                    case "Mois Dernier":
                        var firstLast = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
                        StartDate = firstLast;
                        EndDate = firstLast.AddMonths(1).AddDays(-1);
                        break;
                    default:
                        StartDate = null;
                        EndDate = null;
                        break;
                }
            }
            finally
            {
                _suppressFilterReload = false;
            }

            _ = LoadAsync(resetPage: true);
        }

        [RelayCommand]
        private void ClearSearch() => SearchQuery = string.Empty;

        [RelayCommand]
        private void ResetFilters()
        {
            _suppressFilterReload = true;
            try
            {
                ActivePreset = "Tout";
                StartDate = null;
                EndDate = null;
                SelectedMovementType = "Tous";
                SearchQuery = string.Empty;
                IncludeCancelled = false;
            }
            finally
            {
                _suppressFilterReload = false;
            }
            OnPropertyChanged(nameof(HasSearchText));
            _ = LoadAsync(resetPage: true);
        }

        [RelayCommand]
        private async Task RefreshAsync()
        {
            InfoMessage = null;
            await LoadAsync(resetPage: false);
        }

        [RelayCommand]
        private void PrevPage()
        {
            if (CurrentPage <= 1) return;
            CurrentPage--;
            _ = LoadAsync(resetPage: false);
        }

        [RelayCommand]
        private void NextPage()
        {
            if (CurrentPage >= TotalPages) return;
            CurrentPage++;
            _ = LoadAsync(resetPage: false);
        }

        public async Task LoadAsync(bool resetPage = false)
        {
            if (resetPage) CurrentPage = 1;

            _loadCts?.Cancel();
            _loadCts?.Dispose();
            var cts = new CancellationTokenSource();
            _loadCts = cts;

            IsBusy = true;
            ErrorMessage = null;
            OnPropertyChanged(nameof(IsMovementsEmpty));
            OnPropertyChanged(nameof(IsBatchesEmpty));

            try
            {
                var res = await _productService.GetProductStockCardAsync(
                    productId: _productId,
                    startDate: StartDate,
                    endDate: EndDate,
                    movementType: SelectedMovementType,
                    search: SearchQuery,
                    includeCancelled: IncludeCancelled,
                    page: CurrentPage,
                    pageSize: PageSize,
                    cancellationToken: cts.Token);

                if (cts.IsCancellationRequested) return;

                if (res.Product.Id != Guid.Empty)
                    ProductInfo = res.Product;

                Summary = res.Summary;
                TotalCount = res.TotalCount;
                Movements = new ObservableCollection<ProductStockMovementDto>(res.Movements);
                _allBatches = res.FifoBatches;
                ApplyBatchFilter();

                OnPropertyChanged(nameof(TotalPages));
                OnPropertyChanged(nameof(HasPagination));
                OnPropertyChanged(nameof(CanGoPrevPage));
                OnPropertyChanged(nameof(CanGoNextPage));
                OnPropertyChanged(nameof(PageInfoText));
                OnPropertyChanged(nameof(HasUntrackedDiffWarning));
                OnPropertyChanged(nameof(HasDeficitWarning));
                OnPropertyChanged(nameof(UntrackedDiffText));
                OnPropertyChanged(nameof(DeficitWarningText));
                OnPropertyChanged(nameof(SalesMarginSummaryText));
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!cts.IsCancellationRequested)
                {
                    ErrorMessage = $"Erreur lors du chargement de la fiche de stock : {ex.Message}";
                }
            }
            finally
            {
                if (!cts.IsCancellationRequested)
                {
                    IsBusy = false;
                    OnPropertyChanged(nameof(IsMovementsEmpty));
                    OnPropertyChanged(nameof(IsBatchesEmpty));
                }
            }
        }

        private void ApplyBatchFilter()
        {
            var list = HideDepletedBatches
                ? _allBatches.Where(b => !b.IsDepleted).ToList()
                : _allBatches.ToList();

            FifoBatches = new ObservableCollection<ProductFifoBatchDto>(list);
            OnPropertyChanged(nameof(IsBatchesEmpty));
        }

        [RelayCommand]
        private async Task OpenTransactionDetailsAsync(ProductStockMovementDto? move)
        {
            if (move == null || move.TxId == Guid.Empty) return;
            await OpenTransactionByIdAsync(move.TxId);
        }

        [RelayCommand]
        private async Task OpenBatchTransactionAsync(ProductFifoBatchDto? batch)
        {
            if (batch == null || !batch.SourceTxId.HasValue || batch.SourceTxId.Value == Guid.Empty) return;
            await OpenTransactionByIdAsync(batch.SourceTxId.Value);
        }

        private async Task OpenTransactionByIdAsync(Guid txId)
        {
            try
            {
                IsBusy = true;
                var fullTx = await _transactionService.GetTransactionByIdAsync(txId.ToString());
                if (fullTx == null)
                {
                    MessageBox.Show("Document introuvable ou supprimé.", "Pièce Introuvable", MessageBoxButton.OK, MessageBoxImage.Information);
                    return;
                }

                var detailsVm = new TransactionDetailsViewModel(fullTx);
                var win = new TransactionDetailsWindow
                {
                    DataContext = detailsVm
                };
                detailsVm.CloseRequested += (_, _) => win.Close();
                detailsVm.ReloadRequested += async (_, _) =>
                {
                    HasStockChanged = true;
                    await LoadAsync(resetPage: false);
                };

                var activeWin = Application.Current.Windows.OfType<ProductStockCardWindow>().FirstOrDefault(w => w.IsActive)
                                ?? Application.Current.MainWindow;
                if (activeWin != null && activeWin.IsVisible)
                    win.Owner = activeWin;

                win.ShowDialog();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Impossible d'ouvrir la pièce : {ex.Message}";
            }
            finally
            {
                IsBusy = false;
            }
        }

        [RelayCommand]
        private async Task AdjustStockAsync()
        {
            var breakdown = new InventoryValueBreakdown
            {
                ProductId = _productId,
                ProductName = ProductInfo.Name,
                Brand = ProductInfo.Brand ?? "",
                Reference = ProductInfo.Reference ?? "",
                Quantity = ProductInfo.StockActuel,
                AverageCost = Summary.FifoAvgCost > 0 ? Summary.FifoAvgCost : ProductInfo.BuyingPrice,
                TotalValue = Summary.FifoValue
            };

            var win = new StockAdjustmentWindow(breakdown, _inventoryService);
            var activeWin = Application.Current.Windows.OfType<ProductStockCardWindow>().FirstOrDefault(w => w.IsActive)
                            ?? Application.Current.MainWindow;
            if (activeWin != null && activeWin.IsVisible)
                win.Owner = activeWin;

            if (win.ShowDialog() == true)
            {
                HasStockChanged = true;
                InfoMessage = "Ajustement FIFO enregistré et fiche actualisée.";
                await LoadAsync(resetPage: false);
            }
        }

        [RelayCommand]
        private async Task ExportExcelAsync()
        {
            var safeName = string.Join("_", (ProductInfo.Name ?? "Produit").Split(Path.GetInvalidFileNameChars(), StringSplitOptions.RemoveEmptyEntries));
            if (safeName.Length > 32) safeName = safeName[..32];

            var dlg = new SaveFileDialog
            {
                Title = "Exporter la Fiche de Stock (.xlsx)",
                Filter = "Fichier Excel (*.xlsx)|*.xlsx",
                FileName = $"Fiche_Stock_{safeName}_{DateTime.Now:yyyyMMdd_HHmm}.xlsx"
            };
            if (dlg.ShowDialog() != true) return;

            IsExporting = true;
            ErrorMessage = null;
            try
            {
                var fullCard = await FetchCompleteFilteredCardAsync();
                await Task.Run(() => BuildStockCardWorkbook(dlg.FileName, fullCard, StartDate, EndDate, SelectedMovementType));
                InfoMessage = $"Fiche exportée en Excel : {Path.GetFileName(dlg.FileName)}";
                MessageBox.Show($"Fiche de Stock exportée avec succès !\n\n{dlg.FileName}", "Export Excel", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur export Excel : {ex.Message}";
            }
            finally
            {
                IsExporting = false;
            }
        }

        [RelayCommand]
        private async Task ExportPdfAsync()
        {
            IsExporting = true;
            ErrorMessage = null;
            try
            {
                var fullCard = await FetchCompleteFilteredCardAsync();
                var path = await _pdfGenerationService.GenerateProductStockCardPdfAsync(fullCard, StartDate, EndDate, SelectedMovementType);
                InfoMessage = $"PDF généré : {Path.GetFileName(path)}";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur export PDF : {ex.Message}";
            }
            finally
            {
                IsExporting = false;
            }
        }

        private async Task<ProductStockCardResult> FetchCompleteFilteredCardAsync()
        {
            if (TotalCount <= Movements.Count && Movements.Count > 0)
            {
                return new ProductStockCardResult
                {
                    Product = ProductInfo,
                    Summary = Summary,
                    TotalCount = TotalCount,
                    Movements = Movements.ToList(),
                    FifoBatches = _allBatches.ToList()
                };
            }

            return await _productService.GetProductStockCardAsync(
                productId: _productId,
                startDate: StartDate,
                endDate: EndDate,
                movementType: SelectedMovementType,
                search: SearchQuery,
                includeCancelled: IncludeCancelled,
                page: 1,
                pageSize: 5000);
        }

        private static void BuildStockCardWorkbook(
            string filePath,
            ProductStockCardResult card,
            DateTime? startDate,
            DateTime? endDate,
            string movementType)
        {
            using var workbook = new XLWorkbook();

            // Sheet 1: Grand Livre des Mouvements
            var ws1 = workbook.Worksheets.Add("Mouvements_Stock");
            ws1.Cell(1, 1).Value = $"FICHE DE STOCK : {card.Product.Name}";
            ws1.Cell(1, 1).Style.Font.Bold = true;
            ws1.Cell(1, 1).Style.Font.FontSize = 13;
            ws1.Cell(1, 1).Style.Font.FontColor = XLColor.FromHtml("#1E3A8A");

            string periodText = (startDate.HasValue || endDate.HasValue)
                ? $"Période : {(startDate?.ToString("dd/MM/yyyy") ?? "Origine")} -> {(endDate?.ToString("dd/MM/yyyy") ?? "Aujourd'hui")}"
                : "Période : Historique complet";

            ws1.Cell(2, 1).Value = $"Réf: {card.Product.DisplayRef} | Code-barres: {card.Product.DisplayBarcode} | {card.Product.DisplayMeta} | {periodText} | Filtre: {movementType}";
            ws1.Cell(2, 1).Style.Font.FontColor = XLColor.FromHtml("#475569");

            ws1.Cell(3, 1).Value = $"Stock Actuel: {card.Product.StockActuel} u | Initial Période: {card.Summary.OpeningQty:N0} u | Entrées (+): {card.Summary.TotalInQty:N0} u | Sorties (-): {card.Summary.TotalOutQty:N0} u | Réservé: {card.Summary.TotalReservedQty:N0} u | Valeur FIFO: {card.Summary.FifoValue:N2} DA | Marge Ventes: {card.Summary.SalesMarginTotal:N2} DA";
            ws1.Cell(3, 1).Style.Font.Bold = true;

            var headers1 = new[]
            {
                "Date & Heure", "Mouvement", "Origine", "Réf. Pièce", "Client / Fournisseur",
                "Opérateur / Livreur", "Entrée (+)", "Sortie (-)", "Prix U. (DA)", "Remise (%)",
                "Total Ligne (DA)", "Coût FIFO (DA)", "Marge (DA)", "Solde Après (u)", "Statut", "Note"
            };

            const int headerRow = 5;
            for (int c = 0; c < headers1.Length; c++)
            {
                var cell = ws1.Cell(headerRow, c + 1);
                cell.Value = headers1[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#1E293B");
                cell.Style.Alignment.Horizontal = XLAlignmentHorizontalValues.Center;
            }

            int r = headerRow + 1;
            decimal activeIn = 0m, activeOut = 0m, activeLineSales = 0m, activeFifoSales = 0m, activeMargin = 0m;

            foreach (var m in card.Movements)
            {
                ws1.Cell(r, 1).Value = m.LocalCreatedAt;
                ws1.Cell(r, 1).Style.DateFormat.Format = "dd/MM/yyyy HH:mm";
                ws1.Cell(r, 2).Value = m.MovementType;
                ws1.Cell(r, 3).Value = m.DisplaySourceLabel;
                ws1.Cell(r, 4).Value = m.DocRef;
                ws1.Cell(r, 5).Value = m.PartyName;
                ws1.Cell(r, 6).Value = m.OperatorName;
                ws1.Cell(r, 7).Value = m.Direction == "IN" ? m.RawQty : 0m;
                ws1.Cell(r, 8).Value = m.Direction == "OUT" ? m.RawQty : 0m;
                ws1.Cell(r, 9).Value = m.UnitPrice;
                ws1.Cell(r, 10).Value = m.DiscountPercent;
                ws1.Cell(r, 11).Value = m.LineTotal;
                ws1.Cell(r, 12).Value = m.FifoCost;
                if (m.MarginAmount.HasValue)
                    ws1.Cell(r, 13).Value = m.MarginAmount.Value;
                else
                    ws1.Cell(r, 13).Value = "—";
                ws1.Cell(r, 14).Value = m.RunningBalance;
                ws1.Cell(r, 15).Value = m.IsCancelled ? "Annulée" : "Active";
                ws1.Cell(r, 16).Value = m.Notes ?? "";

                ws1.Range(r, 7, r, 8).Style.NumberFormat.Format = "#,##0";
                ws1.Range(r, 9, r, 13).Style.NumberFormat.Format = "#,##0.00";
                ws1.Cell(r, 14).Style.NumberFormat.Format = "#,##0";

                if (m.IsCancelled)
                {
                    ws1.Row(r).Style.Font.FontColor = XLColor.FromHtml("#94A3B8");
                }
                else
                {
                    if (m.Direction == "IN") activeIn += m.RawQty;
                    else activeOut += m.RawQty;

                    if (m.Category == "sale")
                    {
                        activeLineSales += m.LineTotal;
                        activeFifoSales += m.FifoCost;
                    }
                    else if (m.Category == "sale_return")
                    {
                        activeLineSales -= m.LineTotal;
                        activeFifoSales -= m.FifoCost;
                    }

                    if (m.MarginAmount.HasValue)
                        activeMargin += m.MarginAmount.Value;
                }

                r++;
            }

            // Summary footer
            ws1.Cell(r, 1).Value = "TOTAUX ACTIFS";
            ws1.Cell(r, 7).Value = activeIn;
            ws1.Cell(r, 8).Value = activeOut;
            ws1.Cell(r, 11).Value = activeLineSales;
            ws1.Cell(r, 12).Value = activeFifoSales;
            ws1.Cell(r, 13).Value = activeMargin;
            ws1.Cell(r, 14).Value = card.Summary.ClosingQty;
            ws1.Range(r, 1, r, headers1.Length).Style.Font.Bold = true;
            ws1.Range(r, 1, r, headers1.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#F1F5F9");
            ws1.Range(r, 7, r, 8).Style.NumberFormat.Format = "#,##0";
            ws1.Range(r, 11, r, 13).Style.NumberFormat.Format = "#,##0.00";
            ws1.Cell(r, 14).Style.NumberFormat.Format = "#,##0";

            ws1.Columns().AdjustToContents();

            // Sheet 2: Lots FIFO
            var ws2 = workbook.Worksheets.Add("Lots_FIFO");
            var headers2 = new[]
            {
                "Date Lot", "Réf. Source", "Origine", "Tiers",
                "Qté Initiale", "Qté Consommée", "Qté Restante", "Coût Unitaire FIFO (DA)", "Valeur Restante (DA)", "Statut"
            };
            for (int c = 0; c < headers2.Length; c++)
            {
                var cell = ws2.Cell(1, c + 1);
                cell.Value = headers2[c];
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml("#0F766E");
                cell.Style.Alignment.Horizontal = XLAlignmentHorizontalValues.Center;
            }

            int r2 = 2;
            foreach (var b in card.FifoBatches)
            {
                ws2.Cell(r2, 1).Value = b.LocalBatchDate;
                ws2.Cell(r2, 1).Style.DateFormat.Format = "dd/MM/yyyy HH:mm";
                ws2.Cell(r2, 2).Value = b.SourceRef;
                ws2.Cell(r2, 3).Value = b.SourceType;
                ws2.Cell(r2, 4).Value = b.PartyName;
                ws2.Cell(r2, 5).Value = b.OriginalQuantity;
                ws2.Cell(r2, 6).Value = b.ConsumedQuantity;
                ws2.Cell(r2, 7).Value = b.RemainingQuantity;
                ws2.Cell(r2, 8).Value = b.UnitCost;
                ws2.Cell(r2, 9).Value = b.RemainingValue;
                ws2.Cell(r2, 10).Value = b.StatusLabel;

                ws2.Range(r2, 5, r2, 7).Style.NumberFormat.Format = "#,##0";
                ws2.Range(r2, 8, r2, 9).Style.NumberFormat.Format = "#,##0.00";
                r2++;
            }

            ws2.Cell(r2, 1).Value = "TOTAL FIFO ACTIF";
            ws2.Cell(r2, 7).Value = card.Summary.FifoQty;
            ws2.Cell(r2, 9).Value = card.Summary.FifoValue;
            ws2.Range(r2, 1, r2, headers2.Length).Style.Font.Bold = true;
            ws2.Range(r2, 1, r2, headers2.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#F1F5F9");
            ws2.Cell(r2, 7).Style.NumberFormat.Format = "#,##0";
            ws2.Cell(r2, 9).Style.NumberFormat.Format = "#,##0.00";
            ws2.Columns().AdjustToContents();

            workbook.SaveAs(filePath);
        }

        public void Dispose()
        {
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            _loadCts?.Cancel();
            _loadCts?.Dispose();
        }
    }
}
