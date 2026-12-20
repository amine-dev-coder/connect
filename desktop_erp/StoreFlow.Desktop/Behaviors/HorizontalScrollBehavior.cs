using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;

namespace StoreFlow.Desktop.Behaviors
{
    public static class HorizontalScrollBehavior
    {
        public static readonly DependencyProperty EnableProperty =
            DependencyProperty.RegisterAttached("Enable", typeof(bool), typeof(HorizontalScrollBehavior), new PropertyMetadata(false, OnEnableChanged));

        public static bool GetEnable(DependencyObject obj) => (bool)obj.GetValue(EnableProperty);
        public static void SetEnable(DependencyObject obj, bool value) => obj.SetValue(EnableProperty, value);

        private static WeakReference<ScrollViewer>? _currentScrollViewer;

        private static void OnEnableChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is DataGrid grid)
            {
                grid.Loaded -= Grid_Loaded;
                grid.Unloaded -= Grid_Unloaded;
                grid.MouseEnter -= Grid_MouseEnter;
                grid.MouseLeave -= Grid_MouseLeave;
                grid.PreviewMouseWheel -= Grid_PreviewMouseWheel;

                if ((bool)e.NewValue)
                {
                    grid.Loaded += Grid_Loaded;
                    grid.Unloaded += Grid_Unloaded;
                    grid.MouseEnter += Grid_MouseEnter;
                    grid.MouseLeave += Grid_MouseLeave;
                    grid.PreviewMouseWheel += Grid_PreviewMouseWheel;
                    ScrollViewer.SetPanningMode(grid, PanningMode.Both);
                }
            }
        }

        private static void Grid_MouseEnter(object sender, MouseEventArgs e)
        {
            var sv = FindScrollViewer(sender as DependencyObject);
            _currentScrollViewer = sv != null ? new WeakReference<ScrollViewer>(sv) : null;
        }

        private static void Grid_MouseLeave(object sender, MouseEventArgs e)
        {
            var leftSv = FindScrollViewer(sender as DependencyObject);
            if (_currentScrollViewer != null
                && _currentScrollViewer.TryGetTarget(out var activeSv)
                && ReferenceEquals(activeSv, leftSv))
            {
                _currentScrollViewer = null;
            }
        }

        private static void Grid_Loaded(object sender, RoutedEventArgs e)
        {
            if (sender is UIElement element)
            {
                var source = PresentationSource.FromVisual(element) as HwndSource;
                if (source != null)
                {
                    source.RemoveHook(WndProc);
                    source.AddHook(WndProc);
                }
            }
        }

        private static void Grid_Unloaded(object sender, RoutedEventArgs e)
        {
            var unloadedSv = FindScrollViewer(sender as DependencyObject);
            if (_currentScrollViewer != null
                && (!_currentScrollViewer.TryGetTarget(out var activeSv) || ReferenceEquals(activeSv, unloadedSv)))
            {
                _currentScrollViewer = null;
            }

            if (sender is UIElement element)
            {
                var source = PresentationSource.FromVisual(element) as HwndSource;
                source?.RemoveHook(WndProc);
            }
        }

        private const int WM_MOUSEHWHEEL = 0x020E;

        private static IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg == WM_MOUSEHWHEEL
                && _currentScrollViewer != null
                && _currentScrollViewer.TryGetTarget(out var scrollViewer))
            {
                int delta = (short)((wParam.ToInt64() >> 16) & 0xFFFF);
                if (delta > 0)
                {
                    for (int i = 0; i < 3; i++) scrollViewer.LineRight();
                }
                else if (delta < 0)
                {
                    for (int i = 0; i < 3; i++) scrollViewer.LineLeft();
                }
                handled = true;
            }
            return IntPtr.Zero;
        }

        private static void Grid_PreviewMouseWheel(object sender, MouseWheelEventArgs e)
        {
            if (Keyboard.Modifiers == ModifierKeys.Shift)
            {
                var sv = FindScrollViewer(sender as DependencyObject);
                if (sv != null)
                {
                    if (e.Delta < 0)
                        for (int i=0; i<3; i++) sv.LineRight();
                    else
                        for (int i=0; i<3; i++) sv.LineLeft();
                    e.Handled = true;
                }
            }
        }

        private static ScrollViewer? FindScrollViewer(DependencyObject? depObj)
        {
            if (depObj == null) return null;
            if (depObj is ScrollViewer viewer) return viewer;
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(depObj); i++)
            {
                var child = VisualTreeHelper.GetChild(depObj, i);
                var result = FindScrollViewer(child);
                if (result != null) return result;
            }
            return null;
        }
    }
}
