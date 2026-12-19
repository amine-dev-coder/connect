using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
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
    public partial class AchatsHistoriqueViewModel : ObservableObject
    {
        private readonly ITransactionService _transactionService;
        private readonly IPdfGenerationService _pdfGenerationService;
        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _searchDebounceCts;
        private bool _suppressReload;

        public AchatsHistoriqueViewModel(
            ITransactionService transactionService,
            IPdfGenerationService pdfGenerationService)
        {
            _transactionService = transactionService;
            _pdfGenerationService = pdfGenerationService;

            SupplierOptions.Add(new PurchaseHistorySupplierOption { Id = null, Name = "Tous les fournisseurs" });
            _selectedSupplier = SupplierOptions[0];

            _ = LoadAsync(resetPage: true);
        }

        // ============================================================
        // Collections & Selected Row
        // ============================================================

        [ObservableProperty]
        private ObservableCollection<TransactionWithParty> _items = new();

        [ObservableProperty]
        private TransactionWithParty? _selectedTransaction;

        public bool HasSelection => SelectedTransaction != null;

        partial void OnSelectedTransactionChanged(TransactionWithParty? value)
        {
            OnPropertyChanged(nameof(HasSelection));
            ViewDetailsCommand.NotifyCanExecuteChanged();
        }

        // ============================================================
        // Tabs (0 = Achats, 1 = Avoirs Fournisseurs, 2 = Paiements Fournisseurs)
        // ============================================================

        [ObservableProperty]
        private int _activeTabIndex;

        public bool IsPurchasesTabActive => ActiveTabIndex == 0;
        public bool IsReturnsTabActive => ActiveTabIndex == 1;
        public bool IsPaymentsTabActive => ActiveTabIndex == 2;

        private string ActiveCategory => ActiveTabIndex switch
        {
            1 => TransactionCategory.PurchaseReturn,
            2 => TransactionCategory.SupplierPayment,
            _ => TransactionCategory.Purchase
        };

        [RelayCommand]
        private void SelectTab(string tabIndexStr)
        {
            if (int.TryParse(tabIndexStr, out int idx) && idx is >= 0 and <= 2)
            {
                ActiveTabIndex = idx;
            }
        }

        partial void OnActiveTabIndexChanged(int value)
        {
            OnPropertyChanged(nameof(IsPurchasesTabActive));
            OnPropertyChanged(nameof(IsReturnsTabActive));
            OnPropertyChanged(nameof(IsPaymentsTabActive));

            if (_suppressReload) return;

            if (value != 0 && SelectedStatus is "Payée" or "Partielle" or "Impayée")
            {
                _suppressReload = true;
                SelectedStatus = "Tous";
                _suppressReload = false;
            }

            SelectedTransaction = null;
            _ = LoadAsync(resetPage: true);
        }

        // ============================================================
        // Loading & Error Banner
        // ============================================================

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private bool _isExporting;

        [ObservableProperty]
        private string? _errorMessage;

        public bool HasError => !string.IsNullOrWhiteSpace(ErrorMessage);

        partial void OnErrorMessageChanged(string? value) => OnPropertyChanged(nameof(HasError));

        // ============================================================
        // 4 Executive KPI Cards (strictly active, excludes cancelled)
        // ============================================================

        [ObservableProperty]
        private decimal _kpiNetPurchases;

        [ObservableProperty]
        private decimal _kpiActivePurchasesTotal;

        [ObservableProperty]
        private decimal _kpiReturnsTotal;

        [ObservableProperty]
        private decimal _kpiPurchasesPaid;

        [ObservableProperty]
        private decimal _kpiPurchasesRemaining;

        [ObservableProperty]
        private decimal _kpiPaymentsTotal;

        [ObservableProperty]
        private int _kpiActivePurchasesCount;

        [ObservableProperty]
        private int _kpiCancelledPurchasesCount;

        [ObservableProperty]
        private int _kpiReturnsCount;

        [ObservableProperty]
        private int _kpiPaymentsCount;

        public string KpiPurchasesSubtitle =>
            $"{KpiActivePurchasesCount} achat(s) actif(s)  •  Retours : -{KpiReturnsTotal:N2} DA";

        public string KpiPaidSubtitle
        {
            get
            {
                if (KpiActivePurchasesTotal <= 0m) return "0,0 % réglé à l'achat";
                decimal pct = Math.Round((KpiPurchasesPaid / KpiActivePurchasesTotal) * 100m, 1);
                return $"{pct:N1} % réglé à la facturation";
            }
        }

        public string KpiRemainingSubtitle =>
            KpiCancelledPurchasesCount > 0
                ? $"{KpiCancelledPurchasesCount} achat(s) annulé(s) exclu(s)"
                : "Soldes en attente sur achats actifs";

        public string KpiPaymentsSubtitle =>
            $"{KpiPaymentsCount} règlement(s) fournisseur enregistré(s)";

        public bool IsEmptyState => !IsLoading && Items.Count == 0;

        partial void OnIsLoadingChanged(bool value) => OnPropertyChanged(nameof(IsEmptyState));

        // ============================================================
        // Period & Multi-Criteria Filters
        // ============================================================

        [ObservableProperty]
        private string _selectedPeriodPreset = "Tout";

        [ObservableProperty]
        private DateTime? _filterStartDate;

        [ObservableProperty]
        private DateTime? _filterEndDate;

        [ObservableProperty]
        private string _searchQuery = string.Empty;

        [ObservableProperty]
        private string _selectedStatus = "Tous";

        [ObservableProperty]
        private string _selectedPaymentMethod = "Tous";

        [ObservableProperty]
        private string _selectedSource = "Tous";

        [ObservableProperty]
        private PurchaseHistorySupplierOption? _selectedSupplier;

        public ObservableCollection<PurchaseHistorySupplierOption> SupplierOptions { get; } = new();

        public List<string> StatusOptions { get; } = new()
        {
            "Tous", "Actives", "Payée", "Partielle", "Impayée", "Annulée"
        };

        public List<string> PaymentMethodOptions { get; } = new()
        {
            "Tous", "Espèces", "Chèque", "Virement", "TPE / Carte"
        };

        public List<string> SourceOptions { get; } = new()
        {
            "Tous", "Achat Direct (ERP)", "Bon de Commande", "Paiement Manuel", "Paiement Exclusif (PE)", "Avoir / Retour"
        };

        partial void OnSearchQueryChanged(string value)
        {
            if (_suppressReload) return;
            _searchDebounceCts?.Cancel();
            _searchDebounceCts?.Dispose();
            var cts = new CancellationTokenSource();
            _searchDebounceCts = cts;

            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(220, cts.Token);
                    if (!cts.Token.IsCancellationRequested)
                    {
                        await System.Windows.Application.Current.Dispatcher.InvokeAsync(
                            () => _ = LoadAsync(resetPage: true));
                    }
                }
                catch (OperationCanceledException) { }
            });
        }

        partial void OnSelectedStatusChanged(string value)
        {
            if (!_suppressReload) _ = LoadAsync(resetPage: true);
        }

        partial void OnSelectedPaymentMethodChanged(string value)
        {
            if (!_suppressReload) _ = LoadAsync(resetPage: true);
        }

        partial void OnSelectedSourceChanged(string value)
        {
            if (!_suppressReload) _ = LoadAsync(resetPage: true);
        }

        partial void OnSelectedSupplierChanged(PurchaseHistorySupplierOption? value)
        {
            if (!_suppressReload) _ = LoadAsync(resetPage: true);
        }

        partial void OnFilterStartDateChanged(DateTime? value)
        {
            if (_suppressReload) return;
            SelectedPeriodPreset = "Personnalisé";
            _ = LoadAsync(resetPage: true);
        }

        partial void OnFilterEndDateChanged(DateTime? value)
        {
            if (_suppressReload) return;
            SelectedPeriodPreset = "Personnalisé";
            _ = LoadAsync(resetPage: true);
        }

        [RelayCommand]
        private void SelectPeriodPreset(string preset)
        {
            _suppressReload = true;
            try
            {
                SelectedPeriodPreset = preset;
                var today = DateTime.Today;
                switch (preset)
                {
                    case "Aujourd'hui":
                        FilterStartDate = today;
                        FilterEndDate = today;
                        break;
                    case "7J":
                        FilterStartDate = today.AddDays(-6);
                        FilterEndDate = today;
                        break;
                    case "Ce Mois":
                        FilterStartDate = new DateTime(today.Year, today.Month, 1);
                        FilterEndDate = today;
                        break;
                    case "Mois Dernier":
                        var firstLastMonth = new DateTime(today.Year, today.Month, 1).AddMonths(-1);
                        FilterStartDate = firstLastMonth;
                        FilterEndDate = firstLastMonth.AddMonths(1).AddDays(-1);
                        break;
                    default:
                        SelectedPeriodPreset = "Tout";
                        FilterStartDate = null;
                        FilterEndDate = null;
                        break;
                }
            }
            finally
            {
                _suppressReload = false;
            }

            _ = LoadAsync(resetPage: true);
        }

        [RelayCommand]
        private void ClearSearch() => SearchQuery = string.Empty;

        [RelayCommand]
        private void ResetFilters()
        {
            _suppressReload = true;
            try
            {
                SelectedPeriodPreset = "Tout";
                FilterStartDate = null;
                FilterEndDate = null;
                SearchQuery = string.Empty;
                SelectedStatus = "Tous";
                SelectedPaymentMethod = "Tous";
                SelectedSource = "Tous";
                SelectedSupplier = SupplierOptions.FirstOrDefault();
            }
            finally
            {
                _suppressReload = false;
            }

            _ = LoadAsync(resetPage: true);
        }

        // ============================================================
        // Pagination
        // ============================================================

        [ObservableProperty]
        private int _currentPage = 1;

        [ObservableProperty]
        private int _pageSize = 25;

        [ObservableProperty]
        private int _totalPages = 1;

        [ObservableProperty]
        private int _totalCount;

        [ObservableProperty]
        private decimal _tabTotalAmount;

        public List<int> AvailablePageSizes { get; } = new() { 15, 25, 50, 100 };

        public bool CanGoPrevious => CurrentPage > 1 && !IsLoading;
        public bool CanGoNext => CurrentPage < TotalPages && !IsLoading;

        public string PageRangeText
        {
            get
            {
                if (TotalCount == 0) return "0 résultat";
                int start = ((CurrentPage - 1) * PageSize) + 1;
                int end = Math.Min(CurrentPage * PageSize, TotalCount);
                return $"{start}–{end} sur {TotalCount}";
            }
        }

        public string CurrentPageBadge => $"Page {CurrentPage} / {TotalPages}";

        partial void OnPageSizeChanged(int value)
        {
            if (!_suppressReload) _ = LoadAsync(resetPage: true);
        }

        [RelayCommand]
        private void FirstPage()
        {
            if (CurrentPage > 1)
            {
                CurrentPage = 1;
                _ = LoadAsync(resetPage: false);
            }
        }

        [RelayCommand]
        private void PreviousPage()
        {
            if (CurrentPage > 1)
            {
                CurrentPage--;
                _ = LoadAsync(resetPage: false);
            }
        }

        [RelayCommand]
        private void NextPage()
        {
            if (CurrentPage < TotalPages)
            {
                CurrentPage++;
                _ = LoadAsync(resetPage: false);
            }
        }

        [RelayCommand]
        private void LastPage()
        {
            if (CurrentPage < TotalPages)
            {
                CurrentPage = TotalPages;
                _ = LoadAsync(resetPage: false);
            }
        }

        [RelayCommand]
        private Task RefreshAsync() => LoadAsync(resetPage: false);

        // ============================================================
        // Server Load
        // ============================================================

        public async Task LoadAsync(bool resetPage = false)
        {
            if (resetPage) CurrentPage = 1;

            _loadCts?.Cancel();
            _loadCts?.Dispose();
            var cts = new CancellationTokenSource();
            _loadCts = cts;

            IsLoading = true;
            ErrorMessage = null;
            NotifyPaginationChanged();

            try
            {
                var result = await _transactionService.GetPurchaseHistoryWorkspaceAsync(
                    category: ActiveCategory,
                    startDate: FilterStartDate,
                    endDate: FilterEndDate,
                    search: SearchQuery,
                    status: SelectedStatus,
                    paymentMethod: SelectedPaymentMethod,
                    source: SelectedSource,
                    supplierId: SelectedSupplier?.Id,
                    page: CurrentPage,
                    pageSize: PageSize,
                    cancellationToken: cts.Token);

                if (cts.Token.IsCancellationRequested) return;

                // Refresh Supplier options smoothly without losing current selection
                if (result.Suppliers.Count > 0)
                {
                    var prevSupplierId = SelectedSupplier?.Id;
                    _suppressReload = true;
                    try
                    {
                        SupplierOptions.Clear();
                        SupplierOptions.Add(new PurchaseHistorySupplierOption { Id = null, Name = "Tous les fournisseurs" });
                        foreach (var s in result.Suppliers)
                            SupplierOptions.Add(s);

                        SelectedSupplier = SupplierOptions.FirstOrDefault(x => x.Id == prevSupplierId) ?? SupplierOptions[0];
                    }
                    finally
                    {
                        _suppressReload = false;
                    }
                }

                // Update Summary KPIs
                KpiActivePurchasesTotal = result.Summary.ActivePurchasesTotal;
                KpiReturnsTotal = result.Summary.ActiveReturnsTotal;
                KpiNetPurchases = result.Summary.NetPurchases;
                KpiPurchasesPaid = result.Summary.PurchasesPaidTotal;
                KpiPurchasesRemaining = result.Summary.PurchasesRemainingTotal;
                KpiActivePurchasesCount = result.Summary.ActivePurchasesCount;
                KpiCancelledPurchasesCount = result.Summary.CancelledPurchasesCount;
                KpiReturnsCount = result.Summary.ReturnsCount;
                KpiPaymentsCount = result.Summary.PaymentsCount;
                KpiPaymentsTotal = result.Summary.PaymentsTotal;

                OnPropertyChanged(nameof(KpiPurchasesSubtitle));
                OnPropertyChanged(nameof(KpiPaidSubtitle));
                OnPropertyChanged(nameof(KpiRemainingSubtitle));
                OnPropertyChanged(nameof(KpiPaymentsSubtitle));

                // Update Pagination & Rows
                TotalCount = result.TotalCount;
                TabTotalAmount = result.TabTotalAmount;
                TotalPages = Math.Max(1, (int)Math.Ceiling(TotalCount / (double)Math.Max(PageSize, 1)));
                if (CurrentPage > TotalPages) CurrentPage = TotalPages;

                Items = new ObservableCollection<TransactionWithParty>(result.Items);
            }
            catch (OperationCanceledException)
            {
                // Superseded by newer query
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Impossible de charger l'historique des achats : {ex.Message}";
            }
            finally
            {
                if (!cts.Token.IsCancellationRequested)
                {
                    IsLoading = false;
                    OnPropertyChanged(nameof(IsEmptyState));
                    NotifyPaginationChanged();
                }
            }
        }

        private void NotifyPaginationChanged()
        {
            OnPropertyChanged(nameof(CanGoPrevious));
            OnPropertyChanged(nameof(CanGoNext));
            OnPropertyChanged(nameof(PageRangeText));
            OnPropertyChanged(nameof(CurrentPageBadge));
        }

        // ============================================================
        // Details Modal & PDF Print
        // ============================================================

        [RelayCommand]
        private void ViewDetails(TransactionWithParty? transaction)
        {
            var target = transaction ?? SelectedTransaction;
            if (target == null) return;

            var detailsVm = new TransactionDetailsViewModel(target);
            var detailsWindow = new TransactionDetailsWindow
            {
                DataContext = detailsVm
            };

            detailsVm.ReloadRequested += (_, _) => _ = LoadAsync(resetPage: false);
            detailsVm.CloseRequested += (_, _) => detailsWindow.Close();

            if (System.Windows.Application.Current?.MainWindow != null &&
                System.Windows.Application.Current.MainWindow.IsVisible)
            {
                detailsWindow.Owner = System.Windows.Application.Current.MainWindow;
            }

            detailsWindow.ShowDialog();
        }

        [RelayCommand]
        private async Task PrintPdfAsync(TransactionWithParty? transaction)
        {
            var target = transaction ?? SelectedTransaction;
            if (target == null) return;

            try
            {
                await _pdfGenerationService.GenerateTransactionPdfAsync(target, target.Items ?? new List<TransactionItem>());
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'impression PDF : {ex.Message}";
            }
        }

        // ============================================================
        // Excel Export (.xlsx via ClosedXML) — Dual-Sheet Executive Workbook
        // ============================================================

        [RelayCommand]
        private async Task ExportExcelAsync()
        {
            if (IsExporting) return;

            string tabName = ActiveTabIndex switch
            {
                1 => "Avoirs_Fournisseurs",
                2 => "Paiements_Fournisseurs",
                _ => "Historique_Achats"
            };

            var dialog = new SaveFileDialog
            {
                Title = "Exporter l'historique des achats en Excel",
                Filter = "Classeur Excel (*.xlsx)|*.xlsx",
                FileName = $"{tabName}_{DateTime.Now:yyyyMMdd_HHmm}.xlsx",
                DefaultExt = ".xlsx"
            };

            if (dialog.ShowDialog() != true) return;

            IsExporting = true;
            ErrorMessage = null;

            try
            {
                var fullExport = await _transactionService.GetPurchaseHistoryWorkspaceAsync(
                    category: ActiveCategory,
                    startDate: FilterStartDate,
                    endDate: FilterEndDate,
                    search: SearchQuery,
                    status: SelectedStatus,
                    paymentMethod: SelectedPaymentMethod,
                    source: SelectedSource,
                    supplierId: SelectedSupplier?.Id,
                    page: 1,
                    pageSize: 10000);

                await Task.Run(() => BuildExcelWorkbook(dialog.FileName, tabName, ActiveTabIndex, fullExport.Items));

                int itemLineCount = ActiveTabIndex is 0 or 1
                    ? fullExport.Items.Sum(tx => tx.Items?.Count > 0 ? tx.Items.Count : 1)
                    : fullExport.Items.Count;

                MessageBox.Show(
                    ActiveTabIndex is 0 or 1
                        ? $"Export Excel enregistré avec succès ({fullExport.Items.Count} pièce(s), {itemLineCount} ligne(s) produit).\n{dialog.FileName}"
                        : $"Export Excel enregistré avec succès ({fullExport.Items.Count} ligne(s)).\n{dialog.FileName}",
                    "Export Excel",
                    MessageBoxButton.OK,
                    MessageBoxImage.Information);
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export Excel : {ex.Message}";
            }
            finally
            {
                IsExporting = false;
            }
        }

        public static void BuildExcelWorkbook(
            string filePath,
            string sheetName,
            int tabIndex,
            List<TransactionWithParty> rows)
        {
            using var workbook = new XLWorkbook();
            var ws = workbook.Worksheets.Add(sheetName);

            string[] headers = tabIndex switch
            {
                2 => new[] { "Référence", "Date", "Fournisseur", "Téléphone", "Opérateur", "Mode d'imputation", "Montant Payé (DA)", "Dette Avant (DA)", "Dette Après (DA)", "Méthode", "Statut", "Note" },
                1 => new[] { "Référence", "Date", "Fournisseur", "Téléphone", "Opérateur", "Total Avoir (DA)", "Méthode", "Statut", "Nb Articles", "Articles", "Motif / Note" },
                _ => new[] { "Référence", "Date", "Fournisseur", "Téléphone", "Opérateur", "Source", "Total Net (DA)", "Payé (DA)", "Reste à Payer (DA)", "Remise (DA)", "Méthode", "Statut", "Nb Articles", "Articles", "Note" }
            };

            VentesHistoriqueViewModel.StyleHeaderRow(ws, headers);

            int r = 2;
            decimal sumTotal = 0m;
            decimal sumPaid = 0m;
            decimal sumRemaining = 0m;
            decimal sumDiscount = 0m;

            foreach (var tx in rows)
            {
                if (tabIndex == 2)
                {
                    ws.Cell(r, 1).Value = tx.DisplayReference;
                    ws.Cell(r, 2).Value = tx.LocalCreatedAt;
                    ws.Cell(r, 2).Style.DateFormat.Format = "dd/MM/yyyy HH:mm";
                    ws.Cell(r, 3).Value = tx.PartyName ?? "—";
                    ws.Cell(r, 4).Style.NumberFormat.Format = "@";
                    ws.Cell(r, 4).Value = tx.PartyPhone ?? "—";
                    ws.Cell(r, 5).Value = tx.DisplayDriverOrCreator;
                    ws.Cell(r, 6).Value = tx.AllocationModeDetailLabel;
                    ws.Cell(r, 7).Value = tx.AmountPaid;
                    ws.Cell(r, 8).Value = tx.DebtBefore;
                    ws.Cell(r, 9).Value = tx.DebtAfter;
                    ws.Cell(r, 10).Value = tx.DisplayPaymentMethod;
                    ws.Cell(r, 11).Value = tx.DisplayStatus;
                    ws.Cell(r, 12).Value = tx.Notes ?? "";
                    ws.Range(r, 7, r, 9).Style.NumberFormat.Format = "#,##0.00";
                    if (!tx.IsCancelled) sumPaid += tx.AmountPaid;
                }
                else if (tabIndex == 1)
                {
                    ws.Cell(r, 1).Value = tx.DisplayReference;
                    ws.Cell(r, 2).Value = tx.LocalCreatedAt;
                    ws.Cell(r, 2).Style.DateFormat.Format = "dd/MM/yyyy HH:mm";
                    ws.Cell(r, 3).Value = tx.PartyName ?? "—";
                    ws.Cell(r, 4).Style.NumberFormat.Format = "@";
                    ws.Cell(r, 4).Value = tx.PartyPhone ?? "—";
                    ws.Cell(r, 5).Value = tx.DisplayDriverOrCreator;
                    ws.Cell(r, 6).Value = tx.TotalAmount;
                    ws.Cell(r, 7).Value = tx.DisplayPaymentMethod;
                    ws.Cell(r, 8).Value = tx.DisplayStatus;
                    ws.Cell(r, 9).Value = tx.ItemsCount;
                    ws.Cell(r, 10).Value = tx.ProductsSummary;
                    ws.Cell(r, 11).Value = tx.Notes ?? "";
                    ws.Cell(r, 6).Style.NumberFormat.Format = "#,##0.00";
                    if (!tx.IsCancelled) sumTotal += tx.TotalAmount;
                }
                else
                {
                    ws.Cell(r, 1).Value = tx.DisplayReference;
                    ws.Cell(r, 2).Value = tx.LocalCreatedAt;
                    ws.Cell(r, 2).Style.DateFormat.Format = "dd/MM/yyyy HH:mm";
                    ws.Cell(r, 3).Value = tx.PartyName ?? "—";
                    ws.Cell(r, 4).Style.NumberFormat.Format = "@";
                    ws.Cell(r, 4).Value = tx.PartyPhone ?? "—";
                    ws.Cell(r, 5).Value = tx.DisplayDriverOrCreator;
                    ws.Cell(r, 6).Value = tx.DisplaySourceLabel;
                    ws.Cell(r, 7).Value = tx.TotalAmount;
                    ws.Cell(r, 8).Value = tx.AmountPaid;
                    ws.Cell(r, 9).Value = tx.RemainingAmount;
                    ws.Cell(r, 10).Value = tx.Discount;
                    ws.Cell(r, 11).Value = tx.DisplayPaymentMethod;
                    ws.Cell(r, 12).Value = tx.DisplayStatus;
                    ws.Cell(r, 13).Value = tx.ItemsCount;
                    ws.Cell(r, 14).Value = tx.ProductsSummary;
                    ws.Cell(r, 15).Value = tx.Notes ?? "";
                    ws.Range(r, 7, r, 10).Style.NumberFormat.Format = "#,##0.00";

                    if (!tx.IsCancelled)
                    {
                        sumTotal += tx.TotalAmount;
                        sumPaid += tx.AmountPaid;
                        sumRemaining += tx.RemainingAmount;
                        sumDiscount += tx.Discount;
                    }
                }

                if (tx.IsCancelled)
                {
                    ws.Row(r).Style.Font.FontColor = XLColor.FromHtml("#9CA3AF");
                    ws.Row(r).Style.Font.Strikethrough = true;
                }
                r++;
            }

            // Active Totals Footer Row (Sheet 1)
            ws.Cell(r, 1).Value = "TOTAL ACTIF";
            ws.Row(r).Style.Font.Bold = true;
            ws.Range(r, 1, r, headers.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#F1F5F9");
            if (tabIndex == 2)
            {
                ws.Cell(r, 7).Value = sumPaid;
                ws.Cell(r, 7).Style.NumberFormat.Format = "#,##0.00";
            }
            else if (tabIndex == 1)
            {
                ws.Cell(r, 6).Value = sumTotal;
                ws.Cell(r, 6).Style.NumberFormat.Format = "#,##0.00";
            }
            else
            {
                ws.Cell(r, 7).Value = sumTotal;
                ws.Cell(r, 8).Value = sumPaid;
                ws.Cell(r, 9).Value = sumRemaining;
                ws.Cell(r, 10).Value = sumDiscount;
                ws.Range(r, 7, r, 10).Style.NumberFormat.Format = "#,##0.00";
            }

            ws.SheetView.FreezeRows(1);
            if (r > 2)
            {
                ws.Range(1, 1, r - 1, headers.Length).SetAutoFilter();
            }
            try { ws.Columns(1, headers.Length).AdjustToContents(1, 55); } catch { }

            // Sheet 2: Detailed Product Line Items (for Achats & Avoirs Fournisseurs)
            if (tabIndex is 0 or 1)
            {
                BuildDetailedLinesSheet(workbook, rows);
            }

            workbook.SaveAs(filePath);
        }

        private static void BuildDetailedLinesSheet(
            XLWorkbook workbook,
            List<TransactionWithParty> rows)
        {
            var ws = workbook.Worksheets.Add("Detail_Lignes_Produits");
            string[] headers =
            {
                "Réf. Facture", "Date", "Fournisseur", "Téléphone", "Opérateur", "Source", "Statut",
                "Réf. Produit", "Marque", "Désignation Produit", "Qté", "Qté Retournée",
                "Prix Unitaire (DA)", "Remise (%)", "Total Ligne (DA)"
            };

            VentesHistoriqueViewModel.StyleHeaderRow(ws, headers);

            int r = 2;
            int sumQty = 0;
            decimal sumReturnedQty = 0m;
            decimal sumLineTotal = 0m;

            foreach (var tx in rows)
            {
                var lineItems = tx.Items != null && tx.Items.Count > 0
                    ? tx.Items
                    : new List<TransactionItem>
                    {
                        new TransactionItem
                        {
                            ProductReference = "—",
                            ProductBrand = "—",
                            ProductName = "(Aucun détail article)",
                            Quantity = 0,
                            ReturnedQuantity = 0m,
                            UnitPrice = tx.TotalAmount,
                            DiscountPercent = 0m,
                            TotalPrice = tx.TotalAmount
                        }
                    };

                foreach (var item in lineItems)
                {
                    ws.Cell(r, 1).Value = tx.DisplayReference;
                    ws.Cell(r, 2).Value = tx.LocalCreatedAt;
                    ws.Cell(r, 2).Style.DateFormat.Format = "dd/MM/yyyy HH:mm";
                    ws.Cell(r, 3).Value = tx.PartyName ?? "—";
                    ws.Cell(r, 4).Style.NumberFormat.Format = "@";
                    ws.Cell(r, 4).Value = tx.PartyPhone ?? "—";
                    ws.Cell(r, 5).Value = tx.DisplayDriverOrCreator;
                    ws.Cell(r, 6).Value = tx.DisplaySourceLabel;
                    ws.Cell(r, 7).Value = tx.DisplayStatus;

                    ws.Cell(r, 8).Style.NumberFormat.Format = "@";
                    ws.Cell(r, 8).Value = string.IsNullOrWhiteSpace(item.ProductReference) ? "—" : item.ProductReference;
                    ws.Cell(r, 9).Value = string.IsNullOrWhiteSpace(item.ProductBrand) ? "—" : item.ProductBrand;
                    ws.Cell(r, 10).Value = string.IsNullOrWhiteSpace(item.ProductName) ? "Produit inconnu" : item.ProductName;

                    ws.Cell(r, 11).Value = item.Quantity;
                    ws.Cell(r, 11).Style.NumberFormat.Format = "#,##0";
                    ws.Cell(r, 12).Value = item.ReturnedQuantity;
                    ws.Cell(r, 12).Style.NumberFormat.Format = "#,##0.##";

                    ws.Cell(r, 13).Value = item.UnitPrice;
                    ws.Cell(r, 14).Value = item.DiscountPercent;
                    ws.Cell(r, 15).Value = item.TotalPrice;
                    ws.Range(r, 13, r, 15).Style.NumberFormat.Format = "#,##0.00";

                    if (!tx.IsCancelled)
                    {
                        sumQty += item.Quantity;
                        sumReturnedQty += item.ReturnedQuantity;
                        sumLineTotal += item.TotalPrice;
                    }
                    else
                    {
                        ws.Row(r).Style.Font.FontColor = XLColor.FromHtml("#9CA3AF");
                        ws.Row(r).Style.Font.Strikethrough = true;
                    }

                    r++;
                }
            }

            // Active Totals Footer Row (Sheet 2)
            ws.Cell(r, 1).Value = "TOTAL ACTIF";
            ws.Row(r).Style.Font.Bold = true;
            ws.Range(r, 1, r, headers.Length).Style.Fill.BackgroundColor = XLColor.FromHtml("#F1F5F9");
            ws.Cell(r, 11).Value = sumQty;
            ws.Cell(r, 11).Style.NumberFormat.Format = "#,##0";
            ws.Cell(r, 12).Value = sumReturnedQty;
            ws.Cell(r, 12).Style.NumberFormat.Format = "#,##0.##";
            ws.Cell(r, 15).Value = sumLineTotal;
            ws.Cell(r, 15).Style.NumberFormat.Format = "#,##0.00";

            ws.SheetView.FreezeRows(1);
            if (r > 2)
            {
                ws.Range(1, 1, r - 1, headers.Length).SetAutoFilter();
            }
            try { ws.Columns(1, headers.Length).AdjustToContents(1, 55); } catch { }
        }
    }
}
