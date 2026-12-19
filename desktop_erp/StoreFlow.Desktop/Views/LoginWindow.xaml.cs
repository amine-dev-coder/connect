using System;
using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using StoreFlow.Desktop.ViewModels;

namespace StoreFlow.Desktop.Views
{
    public partial class LoginWindow : Window
    {
        private readonly LoginViewModel _viewModel;
        private bool _isSyncingPassword;

        public LoginWindow(LoginViewModel loginViewModel)
        {
            InitializeComponent();
            _viewModel = loginViewModel;
            DataContext = _viewModel;

            _viewModel.LoginSucceeded += OnLoginSucceeded;
            _viewModel.PropertyChanged += OnViewModelPropertyChanged;

            Loaded += OnLoaded;
            Closed += OnClosed;

            UpdatePasswordFieldVisibility();
            UpdatePasswordPlaceholder();
        }

        private void OnLoaded(object sender, RoutedEventArgs e)
        {
            if (string.IsNullOrWhiteSpace(_viewModel.Email))
            {
                EmailInput.Focus();
            }
            else if (_viewModel.IsPasswordVisible)
            {
                PasswordRevealInput.Focus();
            }
            else
            {
                PasswordInput.Focus();
            }
        }

        private void OnViewModelPropertyChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (e.PropertyName == nameof(LoginViewModel.IsPasswordVisible))
            {
                UpdatePasswordFieldVisibility();
            }
            else if (e.PropertyName == nameof(LoginViewModel.Password))
            {
                SyncPasswordBoxFromViewModel();
                UpdatePasswordPlaceholder();
            }
            else if (e.PropertyName == nameof(LoginViewModel.IsBusy))
            {
                bool enabled = !_viewModel.IsBusy;
                EmailInput.IsEnabled = enabled;
                PasswordInput.IsEnabled = enabled;
                PasswordRevealInput.IsEnabled = enabled;
            }
        }

        private void PasswordInput_PasswordChanged(object sender, RoutedEventArgs e)
        {
            if (_isSyncingPassword) return;
            _isSyncingPassword = true;
            try
            {
                _viewModel.Password = PasswordInput.Password;
                UpdatePasswordPlaceholder();
            }
            finally
            {
                _isSyncingPassword = false;
            }
        }

        private void SyncPasswordBoxFromViewModel()
        {
            if (_isSyncingPassword) return;
            _isSyncingPassword = true;
            try
            {
                var vmPassword = _viewModel.Password ?? string.Empty;
                if (PasswordInput.Password != vmPassword)
                {
                    PasswordInput.Password = vmPassword;
                }
            }
            finally
            {
                _isSyncingPassword = false;
            }
        }

        private void UpdatePasswordFieldVisibility()
        {
            bool visible = _viewModel.IsPasswordVisible;
            PasswordInput.Visibility = visible ? Visibility.Collapsed : Visibility.Visible;
            PasswordRevealInput.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;

            if (IsLoaded)
            {
                if (visible)
                {
                    PasswordRevealInput.Focus();
                    PasswordRevealInput.CaretIndex = PasswordRevealInput.Text.Length;
                }
                else
                {
                    SyncPasswordBoxFromViewModel();
                    PasswordInput.Focus();
                }
            }
        }

        private void UpdatePasswordPlaceholder()
        {
            PasswordPlaceholder.Visibility = string.IsNullOrEmpty(_viewModel.Password)
                ? Visibility.Visible
                : Visibility.Collapsed;
        }

        private void OnLoginSucceeded(object? sender, EventArgs e)
        {
            PasswordInput.Clear();
            Close();
        }

        private void OnClosed(object? sender, EventArgs e)
        {
            _viewModel.LoginSucceeded -= OnLoginSucceeded;
            _viewModel.PropertyChanged -= OnViewModelPropertyChanged;
            PasswordInput.Clear();
            _viewModel.Password = string.Empty;
        }
    }
}
