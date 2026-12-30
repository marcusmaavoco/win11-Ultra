# The setup window, styled after Win11Debloat's "applying changes" card. Dot-sourced by Ultra.ps1, whose
# $Steps, $Rows, $View and $Run it shows. Full = the card on a screen-filling background (first main step);
# otherwise a small card in the bottom-right corner while the PC is in use.
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Ultra setup" WindowStyle="None" ResizeMode="NoResize" AllowsTransparency="True" Background="Transparent"
        FontFamily="Segoe UI Variable Text, Segoe UI" TextOptions.TextFormattingMode="Display" UseLayoutRounding="True">
  <Grid>
    <Border x:Name="Card" Width="500" Margin="25" VerticalAlignment="Center" HorizontalAlignment="Center"
            Background="#2B2B2B" BorderBrush="#404040" BorderThickness="1" CornerRadius="8">
      <Border.Effect><DropShadowEffect Color="Black" Opacity="0.35" BlurRadius="20" ShadowDepth="0"/></Border.Effect>
      <Grid>
        <StackPanel>
          <StackPanel Margin="32,24">
            <TextBlock x:Name="Icon" Text="&#xE895;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="36"
                       Foreground="#0067C0" HorizontalAlignment="Center" Margin="0,0,0,16" RenderTransformOrigin="0.5,0.5">
              <TextBlock.RenderTransform><RotateTransform x:Name="Spin"/></TextBlock.RenderTransform>
              <TextBlock.Triggers>
                <EventTrigger RoutedEvent="Loaded">
                  <BeginStoryboard><Storyboard>
                    <DoubleAnimation Storyboard.TargetName="Spin" Storyboard.TargetProperty="Angle" From="0" To="360"
                                     Duration="0:0:1.5" RepeatBehavior="Forever"/>
                  </Storyboard></BeginStoryboard>
                </EventTrigger>
              </TextBlock.Triggers>
            </TextBlock>
            <TextBlock x:Name="Title" FontSize="20" FontWeight="SemiBold" Foreground="White" HorizontalAlignment="Center" Margin="0,0,0,8"/>
            <TextBlock x:Name="Item" FontSize="13" Foreground="White" Opacity="0.85" TextAlignment="Center" TextTrimming="CharacterEllipsis"/>
            <TextBlock x:Name="Detail" FontSize="12" Foreground="White" Opacity="0.5" TextAlignment="Center" TextTrimming="CharacterEllipsis" Margin="0,4,0,0"/>
          </StackPanel>
          <Border x:Name="Notice" Visibility="Collapsed" BorderBrush="#404040" BorderThickness="0,1,0,0" Padding="24,12,24,14">
            <StackPanel>
              <StackPanel Orientation="Horizontal" Margin="0,0,0,6">
                <TextBlock Text="&#xE7BA;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14" Foreground="#E8912D" VerticalAlignment="Center" Margin="0,0,8,0"/>
                <TextBlock x:Name="NoticeTitle" FontSize="13" FontWeight="SemiBold" Foreground="White"/>
              </StackPanel>
              <StackPanel x:Name="NoticeList" Margin="22,0,0,0"/>
            </StackPanel>
          </Border>
          <Border Background="#202020" BorderBrush="#404040" BorderThickness="0,1,0,0" Padding="16,12" CornerRadius="0,0,8,8">
            <StackPanel>
              <Grid x:Name="Track" Height="6" Margin="0,2,0,8">
                <Border Background="#404040" CornerRadius="3"/>
                <Border x:Name="Fill" Background="#0067C0" CornerRadius="3" HorizontalAlignment="Left" Width="0"/>
              </Grid>
              <Grid>
                <TextBlock x:Name="Banner" FontSize="12" Foreground="White" Opacity="0.55" HorizontalAlignment="Left"/>
                <TextBlock x:Name="Counter" FontSize="12" Foreground="White" Opacity="0.8" HorizontalAlignment="Right"/>
              </Grid>
            </StackPanel>
          </Border>
        </StackPanel>
        <TextBlock x:Name="Elapsed" FontSize="12" Foreground="White" Opacity="0.55" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="14,9,0,0"/>
        <Button x:Name="Minimize" Visibility="Collapsed" HorizontalAlignment="Right" VerticalAlignment="Top" Width="36" Height="32"
                Cursor="Hand" ToolTip="Minimize">
          <Button.Template>
            <ControlTemplate TargetType="Button">
              <Border x:Name="Back" Background="Transparent" CornerRadius="0,8,0,0">
                <TextBlock Text="&#xE921;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="10" Foreground="White"
                           HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <ControlTemplate.Triggers>
                <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Back" Property="Background" Value="#353535"/></Trigger>
              </ControlTemplate.Triggers>
            </ControlTemplate>
          </Button.Template>
        </Button>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

$Ui = @{ window = $null; full = $false; swapping = $false }
$Titles = @{ 'Debloat and essentials' = 'Preparing Windows'; 'Apps' = 'Installing apps'; 'Settings and defaults' = 'Applying settings' }

function Open-Window([bool]$Full) {
    $window = [Windows.Markup.XamlReader]::Parse($Xaml)
    $old = $Ui.window
    $Ui.window = $window; $Ui.full = $Full
    foreach ($name in 'Card', 'Icon', 'Title', 'Item', 'Detail', 'Notice', 'NoticeTitle', 'NoticeList', 'Track', 'Fill', 'Banner', 'Counter', 'Elapsed', 'Minimize') {
        $Ui[$name] = $window.FindName($name)
    }
    $parameters = [Windows.SystemParameters]
    if ($Full) {
        $window.Background = (New-Object Windows.Media.BrushConverter).ConvertFromString('#202020')
        $window.ShowInTaskbar = $false
        if ($DryRun) { $window.Width = 1024; $window.Height = 720; $window.WindowStartupLocation = 'CenterScreen'; $window.ShowInTaskbar = $true }
        else {
            $window.Left = $parameters::VirtualScreenLeft; $window.Top = $parameters::VirtualScreenTop
            $window.Width = $parameters::VirtualScreenWidth; $window.Height = $parameters::VirtualScreenHeight
            $window.Topmost = $true
        }
    } else {
        $window.SizeToContent = 'WidthAndHeight'
        $Ui.Minimize.Visibility = 'Visible'
        $Ui.Minimize.Add_Click({ $Ui.window.WindowState = 'Minimized' })
        # stays in the corner as its height changes
        $window.Add_SizeChanged({ param($sender, $e)
            $area = [Windows.SystemParameters]::WorkArea
            $sender.Left = $area.Right - $sender.ActualWidth; $sender.Top = $area.Bottom - $sender.ActualHeight })
        $window.Add_MouseLeftButtonDown({ param($sender, $e) $sender.DragMove() })
    }
    $window.Add_Closing({ param($sender, $e) if (-not $Run.canClose -and -not $Ui.swapping -and -not $DryRun) { $e.Cancel = $true } })
    Update-Window
    $window.Show()
    if ($old) { $Ui.swapping = $true; $old.Close(); $Ui.swapping = $false }
}

function Update-Window {
    if (-not $Ui.window) { return }
    $stages = @($Steps | ForEach-Object Stage | Select-Object -Unique)
    $stage = if ($View.stage) { $View.stage } else { $stages[0] }
    $mine = @($Steps | Where-Object Stage -eq $stage | ForEach-Object { $Rows[$_.Id] })
    $done = @($mine | Where-Object { $_.result -notin 'Waiting', 'Running' }).Count
    $running = $mine | Where-Object { $_.result -eq 'Running' } | Select-Object -First 1
    $all = @($Steps | ForEach-Object { $Rows[$_.Id] })
    $Ui.Elapsed.Text = Get-Elapsed

    if ($View.finished) {
        $Ui.Icon.RenderTransform = $null
        $Ui.Icon.Text = [string][char]0xE73E; $Ui.Icon.FontSize = 40
        $Ui.Title.Text = 'Setup finished'
        $Ui.Item.Text = $View.status; $Ui.Detail.Text = ''
        $list = @($View.restart); $head = 'To finish:'
        $Ui.Fill.Width = $Ui.Track.ActualWidth
        $left = [Math]::Max(0, [int][Math]::Ceiling(($Run.closeAt - (Get-Date)).TotalSeconds))
        $Ui.Banner.Text = "Restarting in $left s. Save your work"
        $Ui.Counter.Text = ''
    } else {
        $Ui.Title.Text = if ($Titles[$stage]) { $Titles[$stage] } else { $stage }
        $Ui.Item.Text = if ($View.status) { $View.status } elseif ($running) { $running.name } else { '' }
        $Ui.Detail.Text = if ($running) { $running.detail } else { '' }
        $list = @($all | Where-Object { $_.result -in 'Failed', 'Partly' } | Select-Object -Last 4 |
            ForEach-Object { "$($_.name): $($_.detail)" })
        $head = 'Needs a look (details in the log)'
        $width = if ($Ui.Track.ActualWidth) { $Ui.Track.ActualWidth } else { 466 }
        $Ui.Fill.Width = $width * $done / [Math]::Max($mine.Count, 1)
        $Ui.Banner.Text = $View.title
        $Ui.Counter.Text = 'Step {0} of {1}  -  {2} of {3}' -f (1 + [array]::IndexOf($stages, $stage)), $stages.Count, $done, $mine.Count
    }
    if ($list.Count) {
        $Ui.NoticeTitle.Text = $head
        $Ui.NoticeList.Children.Clear()
        foreach ($text in $list) {
            $line = New-Object Windows.Controls.TextBlock
            $line.Text = $text; $line.FontSize = 12; $line.Foreground = [Windows.Media.Brushes]::White
            $line.Opacity = 0.8; $line.TextTrimming = 'CharacterEllipsis'; $line.MaxWidth = 420
            [void]$Ui.NoticeList.Children.Add($line)
        }
        $Ui.Notice.Visibility = 'Visible'
    } else { $Ui.Notice.Visibility = 'Collapsed' }
}

# since Ultra first started, restarts included
function Get-Elapsed {
    $span = [DateTime]::UtcNow - (New-Object DateTime([long]$State.started, [DateTimeKind]::Utc))
    $format = if ($span.TotalHours -ge 1) { '{0}:{1:00}:{2:00}' } else { '{1}:{2:00}' }
    $format -f [int][Math]::Floor($span.TotalHours), $span.Minutes, $span.Seconds
}

function Get-WindowHandle { (New-Object Windows.Interop.WindowInteropHelper($Ui.window)).Handle }

function Save-Picture([string]$Path) {
    $Ui.window.UpdateLayout(); Update-Window; $Ui.window.UpdateLayout()
    $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap([int]$Ui.window.ActualWidth, [int]$Ui.window.ActualHeight, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($Ui.window)
    $png = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $file = [IO.File]::Create($Path)
    try { $png.Save($file) } finally { $file.Dispose() }
}

function Close-Ui {
    $Run.canClose = $true
    if ($Ui.window) { $Ui.window.Close() }
    [Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
}
