using System;
using System.Windows;
using System.Windows.Controls;

namespace StoreFlow.Desktop.Views
{
    public partial class DashboardView : UserControl
    {
        public DashboardView()
        {
            InitializeComponent();
        }

        private void Chart_MouseWheel(object sender, System.Windows.Input.MouseWheelEventArgs e)
        {
            // Prevent the scroll event from bubbling up to the main page ScrollViewer
            // This isolates the chart's zoom interaction from the page's vertical scrolling
            e.Handled = true;
        }
    }
}
