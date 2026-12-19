using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace StoreFlow.Desktop.Behaviors
{
    public static class ComboBoxFixBehavior
    {
        public static readonly DependencyProperty PreserveCaretProperty =
            DependencyProperty.RegisterAttached(
                "PreserveCaret",
                typeof(bool),
                typeof(ComboBoxFixBehavior),
                new PropertyMetadata(false, OnPreserveCaretChanged));

        public static bool GetPreserveCaret(DependencyObject obj)
        {
            return (bool)obj.GetValue(PreserveCaretProperty);
        }

        public static void SetPreserveCaret(DependencyObject obj, bool value)
        {
            obj.SetValue(PreserveCaretProperty, value);
        }

        private static void OnPreserveCaretChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is ComboBox comboBox)
            {
                if ((bool)e.NewValue)
                {
                    comboBox.GotKeyboardFocus += ComboBox_GotKeyboardFocus;
                }
                else
                {
                    comboBox.GotKeyboardFocus -= ComboBox_GotKeyboardFocus;
                    if (comboBox.Template != null && comboBox.Template.FindName("PART_EditableTextBox", comboBox) is TextBox textBox)
                    {
                        textBox.SelectionChanged -= TextBox_SelectionChanged;
                    }
                }
            }
        }

        private static void ComboBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
        {
            if (sender is ComboBox comboBox)
            {
                comboBox.ApplyTemplate(); // Force template generation if not ready
                if (comboBox.Template != null && comboBox.Template.FindName("PART_EditableTextBox", comboBox) is TextBox textBox)
                {
                    textBox.SelectionChanged -= TextBox_SelectionChanged; // prevent double subscribe
                    textBox.SelectionChanged += TextBox_SelectionChanged;
                }
            }
        }

        private static void TextBox_SelectionChanged(object sender, RoutedEventArgs e)
        {
            if (sender is TextBox textBox && textBox.IsKeyboardFocusWithin)
            {
                // When ComboBox filters/refreshes its ItemsSource while the user is typing,
                // WPF internally forces a SelectAll AFTER bindings update.
                // We use Dispatcher to queue our correction after WPF finishes its internal routines.
                if (textBox.SelectionLength == textBox.Text.Length && textBox.Text.Length > 0)
                {
                    if (Mouse.LeftButton == MouseButtonState.Released)
                    {
                        textBox.Dispatcher.BeginInvoke(new Action(() =>
                        {
                            if (textBox.SelectionLength == textBox.Text.Length)
                            {
                                textBox.SelectionLength = 0;
                                textBox.CaretIndex = textBox.Text.Length;
                            }
                        }), System.Windows.Threading.DispatcherPriority.Input);
                    }
                }
            }
        }
    }
}
