using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net.Mail;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Microsoft.Win32;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;
using StoreFlow.Desktop.Utils;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CompanySettingsViewModel : ObservableObject
    {
        private readonly ICompanySettingsService _settingsService;
        private readonly IBackupExportService _backupExportService;

        private CompanySettings _loadedEntity = new();
        private CompanySettings? _savedSnapshot;
        private string? _pendingLogoUploadPath;
        private bool _pendingLogoRemoval;
        private bool _isApplyingSnapshot;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(PreviewCompanyName))]
        private string _companyName = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(PreviewAddress))]
        [NotifyPropertyChangedFor(nameof(HasPreviewAddress))]
        private string _address = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(PreviewContactLine))]
        [NotifyPropertyChangedFor(nameof(HasPreviewContactLine))]
        private string _phone = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(PreviewContactLine))]
        [NotifyPropertyChangedFor(nameof(HasPreviewContactLine))]
        private string _email = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(PreviewLegalLine))]
        [NotifyPropertyChangedFor(nameof(HasPreviewLegalLine))]
        [NotifyPropertyChangedFor(nameof(TaxFormatWarning))]
        [NotifyPropertyChangedFor(nameof(HasTaxFormatWarning))]
        private string _nif = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(PreviewLegalLine))]
        [NotifyPropertyChangedFor(nameof(HasPreviewLegalLine))]
        [NotifyPropertyChangedFor(nameof(TaxFormatWarning))]
        [NotifyPropertyChangedFor(nameof(HasTaxFormatWarning))]
        private string _nis = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(PreviewLegalLine))]
        [NotifyPropertyChangedFor(nameof(HasPreviewLegalLine))]
        private string _rc = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(PreviewLegalLine))]
        [NotifyPropertyChangedFor(nameof(HasPreviewLegalLine))]
        [NotifyPropertyChangedFor(nameof(TaxFormatWarning))]
        [NotifyPropertyChangedFor(nameof(HasTaxFormatWarning))]
        private string _ai = string.Empty;

        [ObservableProperty]
        private string _backupFolderPath = string.Empty;

        [ObservableProperty]
        private bool _driversCanViewAdminProformas;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(LogoSyncBadgeText))]
        [NotifyPropertyChangedFor(nameof(IsLogoCloudSynced))]
        [NotifyPropertyChangedFor(nameof(HasLogo))]
        private string _logoPath = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(LogoSyncBadgeText))]
        [NotifyPropertyChangedFor(nameof(IsLogoCloudSynced))]
        private string? _logoUrl;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasLogo))]
        private ImageSource? _logoPreviewImage;

        [ObservableProperty]
        [NotifyCanExecuteChangedFor(nameof(SaveCommand))]
        [NotifyCanExecuteChangedFor(nameof(RefreshCommand))]
        [NotifyCanExecuteChangedFor(nameof(DiscardChangesCommand))]
        private bool _isLoading;

        [ObservableProperty]
        [NotifyCanExecuteChangedFor(nameof(ExportExcelBackupCommand))]
        private bool _isBackingUp;

        [ObservableProperty]
        [NotifyCanExecuteChangedFor(nameof(DiscardChangesCommand))]
        private bool _hasUnsavedChanges;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasError))]
        private string _errorMessage = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasSuccess))]
        private string _successMessage = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasBackupStatus))]
        private string _backupStatusMessage = string.Empty;

        [ObservableProperty]
        [NotifyPropertyChangedFor(nameof(HasLastBackupFile))]
        private string _lastBackupFilePath = string.Empty;

        [ObservableProperty]
        private string _lastSavedDisplay = "—";

        public bool HasError => !string.IsNullOrWhiteSpace(ErrorMessage);
        public bool HasSuccess => !string.IsNullOrWhiteSpace(SuccessMessage);
        public bool HasBackupStatus => !string.IsNullOrWhiteSpace(BackupStatusMessage);
        public bool HasLastBackupFile => !string.IsNullOrWhiteSpace(LastBackupFilePath) && File.Exists(LastBackupFilePath);
        public bool HasLogo => LogoPreviewImage != null;

        public bool IsLogoCloudSynced =>
            !_pendingLogoRemoval &&
            string.IsNullOrWhiteSpace(_pendingLogoUploadPath) &&
            !string.IsNullOrWhiteSpace(LogoUrl);

        public string LogoSyncBadgeText
        {
            get
            {
                if (_pendingLogoRemoval)
                    return "Logo retiré — Enregistrez pour appliquer";
                if (!string.IsNullOrWhiteSpace(_pendingLogoUploadPath))
                    return "Nouveau logo prêt — Enregistrez pour synchroniser sur le cloud";
                if (!string.IsNullOrWhiteSpace(LogoUrl))
                    return "Synchronisé sur le cloud (Supabase Storage)";
                if (!string.IsNullOrWhiteSpace(LogoPath) && File.Exists(LogoPath))
                    return "Stocké localement (sera envoyé vers le cloud à l'enregistrement)";
                return "Aucun logo configuré";
            }
        }

        // Live PDF Header Preview Computed Properties
        public string PreviewCompanyName => string.IsNullOrWhiteSpace(CompanyName) ? "CONNECT" : CompanyName.Trim();
        public string PreviewAddress => Address?.Trim() ?? string.Empty;
        public bool HasPreviewAddress => !string.IsNullOrWhiteSpace(PreviewAddress);

        public string PreviewContactLine
        {
            get
            {
                var parts = new List<string>();
                if (!string.IsNullOrWhiteSpace(Phone)) parts.Add($"Tél : {Phone.Trim()}");
                if (!string.IsNullOrWhiteSpace(Email)) parts.Add($"Email : {Email.Trim()}");
                return string.Join("  •  ", parts);
            }
        }

        public bool HasPreviewContactLine => !string.IsNullOrWhiteSpace(PreviewContactLine);

        public string PreviewLegalLine
        {
            get
            {
                var parts = new List<string>();
                if (!string.IsNullOrWhiteSpace(Rc)) parts.Add($"RC : {Rc.Trim()}");
                if (!string.IsNullOrWhiteSpace(Nif)) parts.Add($"NIF : {Nif.Trim()}");
                if (!string.IsNullOrWhiteSpace(Nis)) parts.Add($"NIS : {Nis.Trim()}");
                if (!string.IsNullOrWhiteSpace(Ai)) parts.Add($"AI : {Ai.Trim()}");
                return string.Join("  |  ", parts);
            }
        }

        public bool HasPreviewLegalLine => !string.IsNullOrWhiteSpace(PreviewLegalLine);

        public string TaxFormatWarning
        {
            get
            {
                var warnings = new List<string>();
                var nifDigits = DigitsOnly(Nif);
                if (!string.IsNullOrWhiteSpace(Nif) && nifDigits.Length is not (15 or 20))
                    warnings.Add($"NIF ({nifDigits.Length} ch.) : format DZ standard = 15 ou 20 chiffres");

                var nisDigits = DigitsOnly(Nis);
                if (!string.IsNullOrWhiteSpace(Nis) && nisDigits.Length != 15)
                    warnings.Add($"NIS ({nisDigits.Length} ch.) : format DZ standard = 15 chiffres");

                var aiDigits = DigitsOnly(Ai);
                if (!string.IsNullOrWhiteSpace(Ai) && aiDigits.Length != 11)
                    warnings.Add($"AI ({aiDigits.Length} ch.) : format DZ standard = 11 chiffres");

                return string.Join("  •  ", warnings);
            }
        }

        public bool HasTaxFormatWarning => !string.IsNullOrWhiteSpace(TaxFormatWarning);

        public CompanySettingsViewModel(ICompanySettingsService settingsService, IBackupExportService backupExportService)
        {
            _settingsService = settingsService;
            _backupExportService = backupExportService;
        }

        public async Task InitializeAsync()
        {
            await LoadFromServerAsync(autoMigrateLegacyLogo: true);
        }

        private bool CanSave() => !IsLoading;
        private bool CanDiscard() => !IsLoading && HasUnsavedChanges;
        private bool CanExportBackup() => !IsBackingUp;

        [RelayCommand(CanExecute = nameof(CanSave))]
        private async Task RefreshAsync()
        {
            if (HasUnsavedChanges)
            {
                var confirm = MessageBox.Show(
                    "Vous avez des modifications non enregistrées. Recharger les paramètres depuis le serveur et annuler vos modifications locales ?",
                    "Confirmation",
                    MessageBoxButton.YesNo,
                    MessageBoxImage.Question);
                if (confirm != MessageBoxResult.Yes) return;
            }

            await LoadFromServerAsync(autoMigrateLegacyLogo: false);
        }

        [RelayCommand(CanExecute = nameof(CanDiscard))]
        private void DiscardChanges()
        {
            if (_savedSnapshot == null) return;
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            _pendingLogoUploadPath = null;
            _pendingLogoRemoval = false;
            ApplySettingsSnapshot(_savedSnapshot);
            RefreshLogoSyncProperties();
        }

        private async Task LoadFromServerAsync(bool autoMigrateLegacyLogo)
        {
            try
            {
                IsLoading = true;
                ErrorMessage = string.Empty;
                SuccessMessage = string.Empty;
                _pendingLogoUploadPath = null;
                _pendingLogoRemoval = false;

                var loaded = await _settingsService.GetSettingsAsync(forceRefresh: true);

                // Auto-migrate existing local logo into Supabase Storage once when opening Settings
                if (autoMigrateLegacyLogo &&
                    loaded != null &&
                    string.IsNullOrWhiteSpace(loaded.LogoUrl) &&
                    !string.IsNullOrWhiteSpace(loaded.LogoPath) &&
                    File.Exists(loaded.LogoPath))
                {
                    try
                    {
                        var (uploadedUrl, cachePath) = await _settingsService.UploadLogoAsync(loaded.LogoPath);
                        loaded.LogoUrl = uploadedUrl;
                        loaded.LogoPath = cachePath;
                        await _settingsService.SaveSettingsAsync(loaded);
                    }
                    catch
                    {
                        // Non-blocking: admin can still retry on Save.
                    }
                }

                _loadedEntity = loaded ?? new CompanySettings();
                _savedSnapshot = _loadedEntity.Clone();
                ApplySettingsSnapshot(_savedSnapshot);
                RefreshLogoSyncProperties();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors du chargement : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        private void ApplySettingsSnapshot(CompanySettings s)
        {
            _isApplyingSnapshot = true;
            try
            {
                CompanyName = s.CompanyName ?? string.Empty;
                Address = s.Address ?? string.Empty;
                Phone = s.Phone ?? string.Empty;
                Email = s.Email ?? string.Empty;
                Nif = s.Nif ?? string.Empty;
                Nis = s.Nis ?? string.Empty;
                Rc = s.Rc ?? string.Empty;
                Ai = s.Ai ?? string.Empty;
                BackupFolderPath = s.BackupFolderPath ?? string.Empty;
                DriversCanViewAdminProformas = s.DriversCanViewAdminProformas;
                LogoPath = s.LogoPath ?? string.Empty;
                LogoUrl = s.LogoUrl;
                LastSavedDisplay = s.UpdatedAt.HasValue
                    ? AlgiersTimeHelper.ToAlgiersTime(s.UpdatedAt.Value).ToString("dd/MM/yyyy HH:mm", CultureInfo.InvariantCulture)
                    : "—";

                LoadLogoPreview(LogoPath);
                HasUnsavedChanges = false;
            }
            finally
            {
                _isApplyingSnapshot = false;
            }
        }

        [RelayCommand]
        private void BrowseLogo()
        {
            var openFileDialog = new OpenFileDialog
            {
                Filter = "Images (*.png;*.jpeg;*.jpg;*.webp)|*.png;*.jpeg;*.jpg;*.webp|Tous les fichiers (*.*)|*.*",
                Title = "Sélectionner le logo de l'entreprise"
            };

            if (openFileDialog.ShowDialog() == true)
            {
                ErrorMessage = string.Empty;
                SuccessMessage = string.Empty;

                try
                {
                    var fi = new FileInfo(openFileDialog.FileName);
                    if (fi.Length > 5 * 1024 * 1024)
                    {
                        ErrorMessage = "Le logo sélectionné dépasse la limite de 5 Mo.";
                        return;
                    }
                }
                catch { }

                _pendingLogoUploadPath = openFileDialog.FileName;
                _pendingLogoRemoval = false;
                LogoPath = openFileDialog.FileName;
                LoadLogoPreview(LogoPath);
                RefreshLogoSyncProperties();
                RecomputeDirtyState();
            }
        }

        [RelayCommand]
        private void RemoveLogo()
        {
            if (string.IsNullOrWhiteSpace(LogoPath) && string.IsNullOrWhiteSpace(LogoUrl))
                return;

            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;
            _pendingLogoUploadPath = null;
            _pendingLogoRemoval = true;
            LogoPath = string.Empty;
            LogoUrl = null;
            LogoPreviewImage = null;
            RefreshLogoSyncProperties();
            RecomputeDirtyState();
        }

        [RelayCommand]
        private void BrowseBackupFolder()
        {
            var dialog = new OpenFolderDialog
            {
                Title = "Sélectionner le dossier de sauvegarde (ex: G:\\Mon Drive\\StoreFlow_Backups)"
            };

            if (!string.IsNullOrWhiteSpace(BackupFolderPath) && Directory.Exists(BackupFolderPath))
                dialog.InitialDirectory = BackupFolderPath;

            if (dialog.ShowDialog() == true)
            {
                BackupFolderPath = dialog.FolderName;
            }
        }

        [RelayCommand(CanExecute = nameof(CanSave))]
        private async Task SaveAsync()
        {
            ErrorMessage = string.Empty;
            SuccessMessage = string.Empty;

            string cleanName = CompanyName?.Trim() ?? string.Empty;
            if (string.IsNullOrWhiteSpace(cleanName))
            {
                ErrorMessage = "Le nom de l'entreprise est obligatoire.";
                return;
            }

            string cleanEmail = Email?.Trim() ?? string.Empty;
            if (!string.IsNullOrWhiteSpace(cleanEmail))
            {
                try
                {
                    var parsed = new MailAddress(cleanEmail);
                    if (!string.Equals(parsed.Address, cleanEmail, StringComparison.OrdinalIgnoreCase))
                        throw new FormatException();
                }
                catch
                {
                    ErrorMessage = "Format d'adresse email invalide.";
                    return;
                }
            }

            try
            {
                IsLoading = true;

                string? resolvedLogoUrl = LogoUrl;
                string resolvedLogoPath = LogoPath;

                if (_pendingLogoRemoval)
                {
                    resolvedLogoUrl = null;
                    resolvedLogoPath = string.Empty;
                }
                else
                {
                    var localToUpload = _pendingLogoUploadPath;
                    if (string.IsNullOrWhiteSpace(localToUpload) &&
                        string.IsNullOrWhiteSpace(resolvedLogoUrl) &&
                        !string.IsNullOrWhiteSpace(resolvedLogoPath) &&
                        File.Exists(resolvedLogoPath))
                    {
                        localToUpload = resolvedLogoPath;
                    }

                    if (!string.IsNullOrWhiteSpace(localToUpload) && File.Exists(localToUpload))
                    {
                        var (uploadedUrl, cachePath) = await _settingsService.UploadLogoAsync(localToUpload);
                        resolvedLogoUrl = uploadedUrl;
                        resolvedLogoPath = cachePath;
                    }
                }

                var entityToSave = _loadedEntity.Clone();
                entityToSave.CompanyName = cleanName;
                entityToSave.Address = Address?.Trim() ?? string.Empty;
                entityToSave.Phone = Phone?.Trim() ?? string.Empty;
                entityToSave.Email = cleanEmail;
                entityToSave.Nif = Nif?.Trim() ?? string.Empty;
                entityToSave.Nis = Nis?.Trim() ?? string.Empty;
                entityToSave.Rc = Rc?.Trim() ?? string.Empty;
                entityToSave.Ai = Ai?.Trim() ?? string.Empty;
                entityToSave.BackupFolderPath = string.IsNullOrWhiteSpace(BackupFolderPath) ? null : BackupFolderPath.Trim();
                entityToSave.DriversCanViewAdminProformas = DriversCanViewAdminProformas;
                entityToSave.LogoUrl = resolvedLogoUrl;
                entityToSave.LogoPath = resolvedLogoPath;

                await _settingsService.SaveSettingsAsync(entityToSave);

                if (_pendingLogoRemoval)
                {
                    await _settingsService.RemoveCloudLogoAsync();
                }

                _loadedEntity = entityToSave;
                _savedSnapshot = entityToSave.Clone();
                _pendingLogoUploadPath = null;
                _pendingLogoRemoval = false;

                ApplySettingsSnapshot(_savedSnapshot);
                RefreshLogoSyncProperties();
                SuccessMessage = "Paramètres enregistrés et synchronisés avec succès.";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'enregistrement : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
            }
        }

        [RelayCommand(CanExecute = nameof(CanExportBackup))]
        private async Task ExportExcelBackupAsync()
        {
            if (IsBackingUp) return;

            try
            {
                ErrorMessage = string.Empty;
                BackupStatusMessage = string.Empty;

                var nowAlgiers = AlgiersTimeHelper.Now;
                string fileName = $"CONNECT_Backup_{nowAlgiers.ToString("yyyyMMdd_HHmm", CultureInfo.InvariantCulture)}.xlsx";
                string destinationPath;

                if (!string.IsNullOrWhiteSpace(BackupFolderPath))
                {
                    string monthSubdir = Path.Combine(
                        BackupFolderPath.Trim(),
                        nowAlgiers.ToString("yyyy-MM", CultureInfo.InvariantCulture));
                    Directory.CreateDirectory(monthSubdir);
                    destinationPath = Path.Combine(monthSubdir, fileName);
                }
                else
                {
                    var saveDlg = new SaveFileDialog
                    {
                        Filter = "Classeur Excel (*.xlsx)|*.xlsx",
                        DefaultExt = ".xlsx",
                        FileName = fileName,
                        Title = "Exporter le snapshot Excel complet de CONNECT"
                    };
                    if (saveDlg.ShowDialog() != true) return;
                    destinationPath = saveDlg.FileName;
                }

                IsBackingUp = true;
                var result = await _backupExportService.ExportFullExcelSnapshotAsync(destinationPath);
                LastBackupFilePath = result.FilePath;
                BackupStatusMessage = $"Snapshot exporté ({result.TableCount} onglets, {result.TotalRows} lignes) : {result.FilePath}";
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur lors de l'export de sauvegarde : {ex.Message}";
            }
            finally
            {
                IsBackingUp = false;
            }
        }

        [RelayCommand]
        private void OpenLastBackupFile()
        {
            if (!HasLastBackupFile) return;
            try
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = LastBackupFilePath,
                    UseShellExecute = true
                });
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Impossible d'ouvrir le fichier : {ex.Message}";
            }
        }

        partial void OnCompanyNameChanged(string value) => RecomputeDirtyState();
        partial void OnAddressChanged(string value) => RecomputeDirtyState();
        partial void OnPhoneChanged(string value) => RecomputeDirtyState();
        partial void OnEmailChanged(string value) => RecomputeDirtyState();
        partial void OnNifChanged(string value) => RecomputeDirtyState();
        partial void OnNisChanged(string value) => RecomputeDirtyState();
        partial void OnRcChanged(string value) => RecomputeDirtyState();
        partial void OnAiChanged(string value) => RecomputeDirtyState();
        partial void OnBackupFolderPathChanged(string value) => RecomputeDirtyState();
        partial void OnDriversCanViewAdminProformasChanged(bool value) => RecomputeDirtyState();

        private void RecomputeDirtyState()
        {
            if (_isApplyingSnapshot || _savedSnapshot == null) return;

            HasUnsavedChanges =
                !string.Equals(CompanyName?.Trim() ?? string.Empty, _savedSnapshot.CompanyName?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                !string.Equals(Address?.Trim() ?? string.Empty, _savedSnapshot.Address?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                !string.Equals(Phone?.Trim() ?? string.Empty, _savedSnapshot.Phone?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                !string.Equals(Email?.Trim() ?? string.Empty, _savedSnapshot.Email?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                !string.Equals(Nif?.Trim() ?? string.Empty, _savedSnapshot.Nif?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                !string.Equals(Nis?.Trim() ?? string.Empty, _savedSnapshot.Nis?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                !string.Equals(Rc?.Trim() ?? string.Empty, _savedSnapshot.Rc?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                !string.Equals(Ai?.Trim() ?? string.Empty, _savedSnapshot.Ai?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                !string.Equals(BackupFolderPath?.Trim() ?? string.Empty, _savedSnapshot.BackupFolderPath?.Trim() ?? string.Empty, StringComparison.Ordinal) ||
                DriversCanViewAdminProformas != _savedSnapshot.DriversCanViewAdminProformas ||
                _pendingLogoRemoval ||
                !string.IsNullOrWhiteSpace(_pendingLogoUploadPath);
        }

        private void RefreshLogoSyncProperties()
        {
            OnPropertyChanged(nameof(LogoSyncBadgeText));
            OnPropertyChanged(nameof(IsLogoCloudSynced));
            OnPropertyChanged(nameof(HasLogo));
        }

        private void LoadLogoPreview(string? filePath)
        {
            if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath))
            {
                LogoPreviewImage = null;
                return;
            }

            try
            {
                byte[] bytes = File.ReadAllBytes(filePath);
                using var ms = new MemoryStream(bytes);
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.CreateOptions = BitmapCreateOptions.IgnoreImageCache;
                bmp.StreamSource = ms;
                bmp.EndInit();
                bmp.Freeze();
                LogoPreviewImage = bmp;
            }
            catch
            {
                LogoPreviewImage = null;
            }
        }

        private static string DigitsOnly(string? input)
        {
            if (string.IsNullOrWhiteSpace(input)) return string.Empty;
            return new string(input.Where(char.IsDigit).ToArray());
        }
    }
}
