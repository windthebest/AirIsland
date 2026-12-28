using System;
using System.Windows;
using System.Windows.Input;

namespace AirIsland.UI
{
    public partial class PositionSizeWindow : Window
    {
        private readonly IslandWindow _island;
        private bool _updatingUi;

        public PositionSizeWindow(IslandWindow island)
        {
            InitializeComponent();
            _island = island;
            SyncFromIsland();
        }

        public void SyncFromIsland()
        {
            _updatingUi = true;
            ScaleSlider.Value = _island.Settings.IslandScale;
            OffsetXSlider.Value = _island.Settings.OffsetX;
            OffsetYSlider.Value = _island.Settings.OffsetY;
            DragAnywhereCheck.IsChecked = _island.IsRepositionMode;
            UpdateLabels();
            _updatingUi = false;
        }

        private void UpdateLabels()
        {
            ScaleValueText.Text = $"{Math.Round(ScaleSlider.Value * 100)}%";
            OffsetXText.Text = $"{Math.Round(OffsetXSlider.Value)} px";
            OffsetYText.Text = $"{Math.Round(OffsetYSlider.Value)} px";
        }

        private void Header_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
        {
            if (e.ChangedButton == MouseButton.Left)
            {
                DragMove();
            }
        }

        private void ScaleSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
        {
            if (_updatingUi || ScaleValueText == null) return;
            _island.SetPositionAndScale(_island.Settings.OffsetX, _island.Settings.OffsetY, ScaleSlider.Value);
            UpdateLabels();
        }

        private void OffsetSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
        {
            if (_updatingUi || OffsetXText == null || OffsetYText == null) return;
            _island.SetPositionAndScale(OffsetXSlider.Value, OffsetYSlider.Value, _island.Settings.IslandScale);
            UpdateLabels();
        }

        private void DragAnywhere_Changed(object sender, RoutedEventArgs e)
        {
            if (_updatingUi) return;
            _island.SetRepositionMode(DragAnywhereCheck.IsChecked == true);
        }

        private void PresetSmall_Click(object sender, RoutedEventArgs e)
        {
            ScaleSlider.Value = 0.85;
        }

        private void PresetDefault_Click(object sender, RoutedEventArgs e)
        {
            ScaleSlider.Value = 1.00;
        }

        private void PresetLarge_Click(object sender, RoutedEventArgs e)
        {
            ScaleSlider.Value = 1.20;
        }

        private void ResetButton_Click(object sender, RoutedEventArgs e)
        {
            _island.ResetPositionAndSize();
            SyncFromIsland();
        }

        private void CloseButton_Click(object sender, RoutedEventArgs e)
        {
            _island.SetRepositionMode(false);
            Hide();
        }
    }
}
