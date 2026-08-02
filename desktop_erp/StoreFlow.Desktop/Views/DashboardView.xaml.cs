using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;

namespace StoreFlow.Desktop.Views
{
    public partial class DashboardView : UserControl
    {
        private const int WM_MOUSEHWHEEL = 0x020E;
        private HwndSource _hwndSource;

        public DashboardView()
        {
            InitializeComponent();
            this.Loaded += DashboardView_Loaded;
            this.Unloaded += DashboardView_Unloaded;
        }

        private void DashboardView_Loaded(object sender, RoutedEventArgs e)
        {
            var window = Window.GetWindow(this);
            if (window != null)
            {
                _hwndSource = PresentationSource.FromVisual(window) as HwndSource;
                _hwndSource?.AddHook(WndProc);
            }
        }

        private void DashboardView_Unloaded(object sender, RoutedEventArgs e)
        {
            _hwndSource?.RemoveHook(WndProc);
        }

        private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            // Intercept genuine Windows horizontal touchpad/mouse wheel events
            if (msg == WM_MOUSEHWHEEL)
            {
                if (KpiScrollViewer.IsMouseOver)
                {
                    // wParam high word contains the horizontal wheel delta
                    int delta = (short)((wParam.ToInt64() >> 16) & 0xFFFF);
                    
                    // Note: A positive WM_MOUSEHWHEEL delta generally means right scroll, negative means left.
                    // Depending on device settings, we may need to subtract delta to scroll properly, 
                    // or add it. Typically, ScrollViewer.LineRight adds to offset. 
                    // To scroll left when delta is positive (scrolling wheel to the right):
                    KpiScrollViewer.ScrollToHorizontalOffset(KpiScrollViewer.HorizontalOffset + delta);
                    
                    handled = true;
                }
            }
            return IntPtr.Zero;
        }

        private void MainScrollViewer_PreviewMouseWheel(object sender, MouseWheelEventArgs e)
        {
            // Vertical wheel always scrolls the main page!
            // We DO NOT block it even if mouse is over KpiScrollViewer.
            var scrollViewer = (ScrollViewer)sender;
            scrollViewer.ScrollToVerticalOffset(scrollViewer.VerticalOffset - e.Delta);
            e.Handled = true;
        }

        private void CardsScrollViewer_PreviewMouseWheel(object sender, MouseWheelEventArgs e)
        {
            // Do NOT intercept vertical wheel/finger scrolling (up/down).
            // Let the parent vertical ScrollViewer handle it naturally so the whole page scrolls up/down.
            // e.Handled is deliberately left false for standard vertical wheel scrolling!
        }

        private void ScrollLeftBtn_Click(object sender, RoutedEventArgs e)
        {
            KpiScrollViewer.ScrollToHorizontalOffset(KpiScrollViewer.HorizontalOffset - 300);
        }

        private void ScrollRightBtn_Click(object sender, RoutedEventArgs e)
        {
            KpiScrollViewer.ScrollToHorizontalOffset(KpiScrollViewer.HorizontalOffset + 300);
        }

        private void KpiScrollViewer_ScrollChanged(object sender, ScrollChangedEventArgs e)
        {
            if (KpiScrollViewer.HorizontalOffset == 0)
            {
                ScrollLeftBtn.Visibility = Visibility.Collapsed;
            }
            else
            {
                ScrollLeftBtn.Visibility = Visibility.Visible;
            }

            if (KpiScrollViewer.ScrollableWidth > 0 && KpiScrollViewer.HorizontalOffset >= KpiScrollViewer.ScrollableWidth - 1)
            {
                ScrollRightBtn.Visibility = Visibility.Collapsed;
            }
            else
            {
                ScrollRightBtn.Visibility = Visibility.Visible;
            }
        }
    }
}
