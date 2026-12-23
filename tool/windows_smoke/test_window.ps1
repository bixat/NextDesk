# A small window for the Windows smoke test: a button that renames the
# window when pressed, and a text box whose text shows in the title.
Add-Type -AssemblyName System.Windows.Forms
$form = New-Object System.Windows.Forms.Form
$form.Text = 'NDTest ready'
$form.Width = 420
$form.Height = 220
$form.StartPosition = 'Manual'
$form.Left = 900
$form.Top = 120

$button = New-Object System.Windows.Forms.Button
$button.Text = 'Press me'
$button.Left = 20
$button.Top = 20
$button.Width = 120
$button.Add_Click({ $form.Text = 'NDTest pressed' })
$form.Controls.Add($button)

$box = New-Object System.Windows.Forms.TextBox
$box.AccessibleName = 'Notes'
$box.Left = 20
$box.Top = 70
$box.Width = 360
$box.Add_TextChanged({ $form.Text = 'NDTest text:' + $box.Text })
$form.Controls.Add($box)
$form.Add_Shown({ $box.Focus() })

[void]$form.ShowDialog()
