using System.Windows;
using System.Windows.Controls;

namespace OpenGM;

/// Signs in to Speediance without leaving the app. The password goes to Speediance and is not saved.
static class SignInDialog
{
    /// Asks the server on this PC to sign in. The web version uses the same account.
    public static async Task SignIn(string email, string password, string region)
    {
        await Hub.Shared.Api("account/login", "POST", new { email = email.Trim(), password, region });
        await Hub.Shared.RefreshAccount();
    }

    public static void Show()
    {
        if (WorkoutsPage.Unsaved) { Hub.Shared.Say("Save or close the open workout first.", true); return; }
        var dialog = new Window
        {
            Owner = Application.Current.MainWindow, Title = "Sign in to Speediance", WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Background = Theme.Get("Card"), Foreground = Theme.Get("Text"), Width = 430, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false
        };
        var email = new TextBox { Tag = "you@example.com" }; var password = new PasswordBox();
        var region = "Global"; var problem = Ui.Text("", color: "Amber"); problem.Visibility = Visibility.Collapsed;
        var go = Ui.Btn("Sign in", () => { }, Kind.Primary); go.IsDefault = true; go.IsEnabled = false;
        var cancel = Ui.Btn("Cancel", dialog.Close); cancel.IsCancel = true;
        void Ready() => go.IsEnabled = email.Text.Trim().Length > 0 && password.Password.Length > 0;
        email.TextChanged += (_, _) => Ready(); password.PasswordChanged += (_, _) => Ready();
        go.Click += async (_, _) =>
        {
            go.IsEnabled = cancel.IsEnabled = email.IsEnabled = password.IsEnabled = false; problem.Visibility = Visibility.Collapsed;
            try { await SignIn(email.Text, password.Password, region); password.Clear(); dialog.Close(); Hub.Shared.Say("Signed in to Speediance."); return; }
            catch (HubError e) { problem.Text = e.Message; problem.Visibility = Visibility.Visible; }
            cancel.IsEnabled = email.IsEnabled = password.IsEnabled = true; Ready(); password.Focus();
        };
        var form = Ui.Col(14, Ui.Heading("Sign in to Speediance", 18), Ui.Dim("Use the email and password for your Speediance app."),
            Ui.Labeled("Email", email), Ui.Labeled("Password", password),
            Ui.Labeled("Account region", Ui.Choice("Account region", [("Global", "Global (including US and Asia)"), ("EU", "Europe")], region, v => region = v)),
            problem, Ui.Dim("Your password goes to Speediance and is not saved. The web version uses the same sign-in."),
            Ui.Row(8, Ui.Space(), cancel, go));
        form.Margin = new(22); dialog.Content = form;
        dialog.Loaded += (_, _) => { Theme.PaintTitleBar(dialog); email.Focus(); };
        dialog.ShowDialog();
    }
}
