using System.Runtime.CompilerServices;

[assembly: InternalsVisibleTo("WinGetLogic.Tests")]

namespace DeployRCompanion;

public static class ApplicationPackage
{
    public static void ValidateInstaller(string path) { }
}
