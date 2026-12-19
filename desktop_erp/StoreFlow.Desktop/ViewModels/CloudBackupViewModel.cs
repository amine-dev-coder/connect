using System;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using StoreFlow.Desktop.Models;
using StoreFlow.Desktop.Services;

namespace StoreFlow.Desktop.ViewModels
{
    public partial class CloudBackupViewModel : ObservableObject, IDisposable
    {
        private readonly ICloudBackupService _cloudBackupService;
        private CancellationTokenSource? _loadCts;
        private CancellationTokenSource? _pollCts;
        private bool _isPolling;
        private bool _reloginTriggered;

        public event EventHandler? ReloginRequired;

        public ObservableCollection<CloudBackupFileItem> Backups { get; } = new();
        public ObservableCollection<BackupJobRecord> Jobs { get; } = new();

        [ObservableProperty]
        private bool _isAuthorizedAdmin = true;

        [ObservableProperty]
        private bool _isLoading;

        [ObservableProperty]
        private bool _isTriggeringAction;

        [ObservableProperty]
        private string _errorMessage = string.Empty;

        [ObservableProperty]
        private string _statusMessage = string.Empty;

        [ObservableProperty]
        private string _driveFolderName = "StoreFlow-Backups";

        [ObservableProperty]
        private int _totalBackupsCount;

        [ObservableProperty]
        private int _preRestoreCount;

        [ObservableProperty]
        private string _latestBackupDateDisplay = "—";

        [ObservableProperty]
        private string _latestBackupNameDisplay = "Aucune sauvegarde trouvée";

        [ObservableProperty]
        private string _activeJobSummary = "Prêt";

        [ObservableProperty]
        private bool _hasActiveJob;

        [ObservableProperty]
        private Guid? _trackedRestoreJobId;

        [ObservableProperty]
        private bool _isRestoreModalVisible;

        [ObservableProperty]
        private CloudBackupFileItem? _selectedBackupForRestore;

        [ObservableProperty]
        private string _restoreConfirmationText = string.Empty;

        public bool CanConfirmRestore =>
            !IsTriggeringAction &&
            SelectedBackupForRestore != null &&
            string.Equals(RestoreConfirmationText?.Trim(), "RESTAURER", StringComparison.Ordinal);

        public bool HasBackups => Backups.Count > 0;
        public bool HasNoBackups => !IsLoading && Backups.Count == 0;
        public bool HasJobs => Jobs.Count > 0;

        public CloudBackupViewModel(ICloudBackupService cloudBackupService)
        {
            _cloudBackupService = cloudBackupService;
        }

        partial void OnRestoreConfirmationTextChanged(string value)
        {
            OnPropertyChanged(nameof(CanConfirmRestore));
            ConfirmRestoreCommand.NotifyCanExecuteChanged();
        }

        partial void OnIsTriggeringActionChanged(bool value)
        {
            OnPropertyChanged(nameof(CanConfirmRestore));
            ConfirmRestoreCommand.NotifyCanExecuteChanged();
            CreateBackupNowCommand.NotifyCanExecuteChanged();
        }

        public async Task InitializeAsync()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            _loadCts = new CancellationTokenSource();
            var ct = _loadCts.Token;

            IsLoading = true;
            ErrorMessage = string.Empty;
            try
            {
                IsAuthorizedAdmin = await _cloudBackupService.EnsureCurrentUserIsAdminAsync();
                if (!IsAuthorizedAdmin)
                {
                    ErrorMessage = "Accès restreint : seul un compte Administrateur peut gérer les sauvegardes cloud et restaurations.";
                    return;
                }

                await RefreshCoreAsync(ct);
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur de chargement : {ex.Message}";
            }
            finally
            {
                IsLoading = false;
                OnPropertyChanged(nameof(HasBackups));
                OnPropertyChanged(nameof(HasNoBackups));
                OnPropertyChanged(nameof(HasJobs));
            }
        }

        [RelayCommand]
        private async Task RefreshAllAsync()
        {
            await InitializeAsync();
        }

        private async Task RefreshCoreAsync(CancellationToken ct)
        {
            // List first so server-side syncPendingJobs updates any completed backup_jobs rows
            var listRes = await _cloudBackupService.ListBackupsAsync(ct);
            ct.ThrowIfCancellationRequested();

            var jobs = await _cloudBackupService.GetRecentJobsAsync(25);
            ct.ThrowIfCancellationRequested();

            DriveFolderName = listRes.FolderName;

            Backups.Clear();
            foreach (var f in listRes.Files)
            {
                Backups.Add(f);
            }

            UpdateBackupKpis();
            ApplyJobsSnapshot(jobs);
            StartPollingIfNeeded();
        }

        private void UpdateBackupKpis()
        {
            TotalBackupsCount = Backups.Count;
            PreRestoreCount = Backups.Count(b => b.IsPreRestoreSnapshot);

            var latest = Backups.FirstOrDefault();
            LatestBackupDateDisplay = latest != null ? latest.DisplayDateTime : "—";
            LatestBackupNameDisplay = latest != null ? latest.Name : "Aucune sauvegarde trouvée";

            OnPropertyChanged(nameof(HasBackups));
            OnPropertyChanged(nameof(HasNoBackups));
        }

        private void ApplyJobsSnapshot(System.Collections.Generic.List<BackupJobRecord> jobs)
        {
            Jobs.Clear();
            foreach (var j in jobs)
            {
                Jobs.Add(j);
            }

            var active = Jobs.FirstOrDefault(j => j.IsActive);
            HasActiveJob = active != null;
            ActiveJobSummary = active != null
                ? $"{active.ActionLabel} ({active.StatusLabel})"
                : "Prêt";

            if (active != null && string.Equals(active.Action, "restore", StringComparison.OrdinalIgnoreCase))
            {
                TrackedRestoreJobId ??= active.Id;
            }

            OnPropertyChanged(nameof(HasJobs));
        }

        [RelayCommand(CanExecute = nameof(CanCreateBackup))]
        private async Task CreateBackupNowAsync()
        {
            if (IsTriggeringAction || !IsAuthorizedAdmin) return;

            IsTriggeringAction = true;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;

            try
            {
                var res = await _cloudBackupService.TriggerBackupAsync();
                StatusMessage = $"{res.Message} Actualisez la liste Drive dans quelques instants pour voir le nouveau fichier.";
                var jobs = await _cloudBackupService.GetRecentJobsAsync(25);
                ApplyJobsSnapshot(jobs);
                StartPollingIfNeeded();
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Échec du déclenchement de la sauvegarde : {ex.Message}";
                try { ApplyJobsSnapshot(await _cloudBackupService.GetRecentJobsAsync(25)); } catch { }
            }
            finally
            {
                IsTriggeringAction = false;
            }
        }

        private bool CanCreateBackup() => !IsTriggeringAction && IsAuthorizedAdmin;

        [RelayCommand]
        private void OpenRestoreModal(CloudBackupFileItem? backup)
        {
            if (backup == null || !IsAuthorizedAdmin) return;
            if (HasActiveJob)
            {
                ErrorMessage = "Une tâche est déjà en cours. Veuillez attendre qu'elle se termine avant de lancer une restauration.";
                return;
            }

            SelectedBackupForRestore = backup;
            RestoreConfirmationText = string.Empty;
            IsRestoreModalVisible = true;
            OnPropertyChanged(nameof(CanConfirmRestore));
            ConfirmRestoreCommand.NotifyCanExecuteChanged();
        }

        [RelayCommand]
        private void CancelRestoreModal()
        {
            IsRestoreModalVisible = false;
            SelectedBackupForRestore = null;
            RestoreConfirmationText = string.Empty;
        }

        [RelayCommand(CanExecute = nameof(CanConfirmRestore))]
        private async Task ConfirmRestoreAsync()
        {
            if (!CanConfirmRestore || SelectedBackupForRestore == null) return;

            var targetName = SelectedBackupForRestore.Name;
            IsTriggeringAction = true;
            ErrorMessage = string.Empty;
            StatusMessage = string.Empty;

            try
            {
                var res = await _cloudBackupService.TriggerRestoreAsync(targetName);
                IsRestoreModalVisible = false;
                SelectedBackupForRestore = null;
                RestoreConfirmationText = string.Empty;

                if (res.Job != null)
                {
                    TrackedRestoreJobId = res.Job.Id;
                }

                StatusMessage = $"{res.Message} Suivi en direct ci-dessous (ne fermez pas l'application)...";
                var jobs = await _cloudBackupService.GetRecentJobsAsync(25);
                ApplyJobsSnapshot(jobs);
                StartPollingIfNeeded();
            }
            catch (Exception ex)
            {
                IsRestoreModalVisible = false;
                ErrorMessage = $"Impossible de lancer la restauration : {ex.Message}";
                try { ApplyJobsSnapshot(await _cloudBackupService.GetRecentJobsAsync(25)); } catch { }
            }
            finally
            {
                IsTriggeringAction = false;
            }
        }

        private void StartPollingIfNeeded()
        {
            if (!HasActiveJob && !TrackedRestoreJobId.HasValue) return;
            if (_isPolling) return;

            _pollCts?.Cancel();
            _pollCts?.Dispose();
            _pollCts = new CancellationTokenSource();
            var ct = _pollCts.Token;
            _ = PollJobsLoopAsync(ct);
        }

        public void StopPolling()
        {
            _pollCts?.Cancel();
            _pollCts?.Dispose();
            _pollCts = null;
            _isPolling = false;
        }

        private async Task PollJobsLoopAsync(CancellationToken ct)
        {
            _isPolling = true;
            int consecutiveErrors = 0;
            try
            {
                while (!ct.IsCancellationRequested)
                {
                    await Task.Delay(TimeSpan.FromSeconds(4), ct);
                    try
                    {
                        await _cloudBackupService.SyncActiveJobsAsync(ct);
                    }
                    catch
                    {
                        // Best-effort server reconciliation during polling.
                    }

                    List<BackupJobRecord> jobs;
                    try
                    {
                        jobs = await _cloudBackupService.GetRecentJobsAsync(25);
                        consecutiveErrors = 0;
                        // Clear transient lock/timeout warning once DB responds cleanly again.
                        if (!string.IsNullOrEmpty(ErrorMessage) &&
                            (ErrorMessage.Contains("57014", StringComparison.OrdinalIgnoreCase) ||
                             ErrorMessage.Contains("statement timeout", StringComparison.OrdinalIgnoreCase) ||
                             ErrorMessage.Contains("42P01", StringComparison.OrdinalIgnoreCase) ||
                             ErrorMessage.Contains("verrou", StringComparison.OrdinalIgnoreCase)))
                        {
                            ErrorMessage = null;
                        }
                    }
                    catch (OperationCanceledException)
                    {
                        throw;
                    }
                    catch (Exception pollEx)
                    {
                        consecutiveErrors++;
                        bool isTransientLock =
                            pollEx.Message.Contains("57014", StringComparison.OrdinalIgnoreCase) ||
                            pollEx.Message.Contains("statement timeout", StringComparison.OrdinalIgnoreCase) ||
                            pollEx.Message.Contains("42P01", StringComparison.OrdinalIgnoreCase) ||
                            pollEx.Message.Contains("PGRST", StringComparison.OrdinalIgnoreCase);

                        if (isTransientLock && consecutiveErrors < 45)
                        {
                            StatusMessage = "Restauration en cours sur le serveur (synchronisation en attente du déverrouillage)...";
                            continue;
                        }

                        ErrorMessage = $"Erreur suivi des tâches : {pollEx.Message}";
                        if (pollEx.Message.Contains("42501", StringComparison.OrdinalIgnoreCase) ||
                            pollEx.Message.Contains("permission denied", StringComparison.OrdinalIgnoreCase) ||
                            consecutiveErrors >= 10)
                        {
                            StopPolling();
                            return;
                        }
                        continue;
                    }

                    ApplyJobsSnapshot(jobs);

                    if (TrackedRestoreJobId.HasValue)
                    {
                        var tracked = jobs.FirstOrDefault(j => j.Id == TrackedRestoreJobId.Value);
                        if (tracked != null && !tracked.IsActive)
                        {
                            var doneStatus = tracked.Status?.ToLowerInvariant();
                            TrackedRestoreJobId = null;

                            if (doneStatus == "completed")
                            {
                                StatusMessage = $"Restauration de '{tracked.BackupFilename}' terminée avec succès (Snapshot sécurité : {tracked.PreRestoreFilename ?? "créé"}). Reconnexion requise...";
                                StopPolling();

                                if (!_reloginTriggered)
                                {
                                    _reloginTriggered = true;
                                    MessageBox.Show(
                                        $"La base de données a été restaurée avec succès depuis :\n{tracked.BackupFilename}\n\n" +
                                        (string.IsNullOrWhiteSpace(tracked.PreRestoreFilename)
                                            ? ""
                                            : $"Un snapshot de sécurité pré-restauration a été sauvegardé :\n{tracked.PreRestoreFilename}\n\n") +
                                        "Les caches locaux vont être vidés et vous allez être redirigé vers l'écran de connexion pour recharger des données propres.",
                                        "Restauration Terminée",
                                        MessageBoxButton.OK,
                                        MessageBoxImage.Information);

                                    ReloginRequired?.Invoke(this, EventArgs.Empty);
                                }
                                return;
                            }

                            if (doneStatus == "failed")
                            {
                                ErrorMessage = $"La restauration a échoué : {tracked.ErrorMessage ?? "Erreur inconnue"}";
                                StopPolling();
                                return;
                            }
                        }
                    }

                    if (!HasActiveJob)
                    {
                        // Refresh Drive list when a queued backup/restore finishes
                        try
                        {
                            var listRes = await _cloudBackupService.ListBackupsAsync(ct);
                            Backups.Clear();
                            foreach (var f in listRes.Files) Backups.Add(f);
                            UpdateBackupKpis();
                        }
                        catch { }

                        StopPolling();
                        return;
                    }
                }
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                ErrorMessage = $"Erreur suivi des tâches : {ex.Message}";
                StopPolling();
            }
            finally
            {
                _isPolling = false;
            }
        }

        public void Dispose()
        {
            _loadCts?.Cancel();
            _loadCts?.Dispose();
            StopPolling();
        }
    }
}
