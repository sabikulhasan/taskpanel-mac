# TaskPanel for Windows

TaskPanel is a floating notebook for your Google Tasks lists. It keeps tasks in view while you work and lets you add tasks and subtasks, check them off, and drag them into order within a group.

1. Download the Windows ZIP that matches your PC and extract it. Keep the extracted files together and open **TaskPanel.exe**. Both downloads include their .NET runtime.
2. Enable the **Google Tasks API** in your Google Cloud project and download a Google OAuth client JSON for **Desktop app**. You can use the same Desktop client you used for TaskPanel on your Mac.
3. Click **Sign in with Google**, import that JSON, and approve access in your browser using the account you use on Android.
4. Pick a list. Drag a task by the dotted grip and drop it on another row in the same group. The app saves the order to Google Tasks. Windows refreshes the current list about once a minute and on demand.

Drag the title bar to position the notebook. Use **…** to reveal Day / Night, opacity, and Hide. Double-click the notification-area icon to bring a hidden panel back. Right-click it for click-through, disconnect, or quit. When click-through is on, use the tray menu to give the panel mouse input again.

This open-source preview uses your own Desktop OAuth client. If your OAuth audience is External and still in Testing, add your Google account as a test user. Google may require fresh consent after seven days in Testing. This preview is unsigned, so Windows may prompt before first launch.

## Build on Windows

Install the .NET 10 SDK and run:

```powershell
dotnet run --project windows/TaskPanel.Windows.csproj
```

To create a self-contained build:

```powershell
dotnet publish windows/TaskPanel.Windows.csproj -c Release -r win-x64 --self-contained true
```

The browser sign-in uses a local loopback connection and PKCE. The app stores its refresh token encrypted for your Windows user account. Disconnect removes the local token.
