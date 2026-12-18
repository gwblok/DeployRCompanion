using DeployRCompanion;
using System.Text.Json;

var cases = new (string File, string Type, string? Switches, string Expected)[]
{
    ("installer.msi", "msi", null, "msiexec.exe /i \"installer.msi\" /qn /norestart"),
    ("installer.msi", "wix", null, "msiexec.exe /i \"installer.msi\" /qn /norestart"),
    ("setup.exe", "inno", null, "\"setup.exe\" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-"),
    ("setup.exe", "nullsoft", null, "\"setup.exe\" /S"),
    ("setup.exe", "wix", null, "\"setup.exe\" /quiet /norestart"),
    ("setup.exe", "exe", "/quiet /norestart", "\"setup.exe\" /quiet /norestart")
};

foreach (var (file, type, switches, expected) in cases)
{
    var actual = WinGetPackage.BuildInstallationCommand(file, type, switches);
    if (!actual.Equals(expected, StringComparison.Ordinal))
        throw new InvalidOperationException($"Unexpected command for {type}: {actual}");
}

AssertRejected(() => WinGetPackage.BuildInstallationCommand("setup.exe", "exe", "/quiet & whoami"));
AssertRejected(() => WinGetPackage.BuildInstallationCommand("setup.exe", "exe", ""));
AssertRejected(() => WinGetPackage.BuildInstallationCommand("setup.exe", "msix", null));
AssertRejected(() => WinGetPackage.BuildInstallationCommand("..\\setup.exe", "inno", null));
AssertRejected(() => WinGetPackage.BuildInstallationCommand("setup.exe", "msi", null));
AssertRejected(() => WinGetPackage.BuildInstallationCommand("setup.msi", "exe", "/S"));

var selectedPackage = new WinGetSearchResult("Fixture App", "Contoso.FixtureApp", "1.2.3-beta");
var maximumPackageNameLength = 256 - (" [" + selectedPackage.Id + "]").Length;
if (!WinGetPackage.IsSafePackageName(new string('A', maximumPackageNameLength), selectedPackage.Id) ||
    WinGetPackage.IsSafePackageName(new string('A', maximumPackageNameLength + 1), selectedPackage.Id) ||
    WinGetPackage.IsSafePackageName("Fixture\nApp", selectedPackage.Id) ||
    WinGetPackage.IsSafePackageName("Fixture\u0001App", selectedPackage.Id))
    throw new InvalidOperationException("WinGet package-name validation accepted control characters or a generated name over 256 characters.");

var validManifest = InstallerManifest();
using (var document = JsonDocument.Parse(validManifest))
{
    var review = WinGetPackage.SelectInstaller(document.RootElement, selectedPackage, "x64", new string('A', 64));
    if (review.InstallerType != "msi" || review.Locale != "en-US" ||
        review.Sha256 != new string('A', 64) || review.InstallerUrl != "https://downloads.example/fixture.msi")
        throw new InvalidOperationException("The selected manifest details were not preserved for review.");
    WinGetPackage.ValidateManifestIdentity(document.RootElement, selectedPackage, "Wrong generated manifest.");
}
using (var document = JsonDocument.Parse("""{"PackageIdentifier":"Other.Package","PackageVersion":"1.2.3-beta"}"""))
    AssertRejected(() => WinGetPackage.ValidateManifestIdentity(document.RootElement, selectedPackage, "Wrong generated manifest."));

var inheritedManifest = """
    {
      "PackageIdentifier": "Contoso.FixtureApp",
      "PackageVersion": "1.2.3-beta",
      "InstallerType": "inno",
      "InstallerSwitches": { "Silent": "/VERYSILENT /NORESTART" },
      "Installers": [
        {
          "Architecture": "x64",
          "InstallerUrl": "https://downloads.example/fixture.exe",
          "InstallerSha256": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        }
      ]
    }
    """;
using (var document = JsonDocument.Parse(inheritedManifest))
{
    var review = WinGetPackage.SelectInstaller(document.RootElement, selectedPackage, "x64", new string('A', 64));
    if (review.InstallerType != "inno" || review.SilentSwitch != "/VERYSILENT /NORESTART" ||
        WinGetPackage.BuildInstallationCommand("fixture.exe", review.InstallerType, review.SilentSwitch) !=
        "\"fixture.exe\" /VERYSILENT /NORESTART")
        throw new InvalidOperationException("Root installer type or silent switches were not inherited.");
}

var sevenZip = new WinGetSearchResult("7-Zip", "7zip.7zip", "26.06");
var sevenZipManifest = """
    {
      "PackageIdentifier": "7zip.7zip",
      "PackageVersion": 26.06,
      "Installers": [
        {
          "Architecture": "x64",
          "InstallerType": "exe",
          "InstallerUrl": "https://7-zip.org/a/7z-x64.exe",
          "InstallerSha256": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
          "InstallerSwitches": { "Silent": "/S" }
        },
        {
          "Architecture": "x64",
          "InstallerType": "wix",
          "InstallerUrl": "https://7-zip.org/a/7-Zip_26.06_Machine_X64_wix_en-US.msi",
          "InstallerSha256": "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
          "InstallerLocale": "en-US"
        }
      ]
    }
    """;
using (var document = JsonDocument.Parse(sevenZipManifest))
{
    var msi = WinGetPackage.SelectInstaller(document.RootElement, sevenZip, "x64", new string('B', 64));
    if (msi.InstallerType != "wix" ||
        WinGetPackage.BuildInstallationCommand("7-Zip_26.06_Machine_X64_wix_en-US.msi", msi.InstallerType, null) !=
        "msiexec.exe /i \"7-Zip_26.06_Machine_X64_wix_en-US.msi\" /qn /norestart")
        throw new InvalidOperationException("The downloaded 7-Zip MSI hash did not select the Wix MSI manifest entry.");
    var exe = WinGetPackage.SelectInstaller(document.RootElement, sevenZip, "x64", new string('A', 64));
    if (exe.InstallerType != "exe" ||
        WinGetPackage.BuildInstallationCommand("7z-x64.exe", exe.InstallerType, exe.SilentSwitch) != "\"7z-x64.exe\" /S")
        throw new InvalidOperationException("The downloaded 7-Zip EXE hash did not select its safe EXE manifest entry.");
    AssertRejected(() => WinGetPackage.SelectInstaller(document.RootElement, sevenZip, "x64", new string('C', 64)));
}
var neutralManifest = """
    {
      "PackageIdentifier": "7zip.7zip",
      "PackageVersion": 26.06,
      "Installers": [
        {
          "Architecture": "neutral",
          "InstallerType": "wix",
          "InstallerUrl": "https://7-zip.org/a/7-Zip-neutral.msi",
          "InstallerSha256": "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC"
        }
      ]
    }
    """;
using (var document = JsonDocument.Parse(neutralManifest))
{
    var review = WinGetPackage.SelectInstaller(document.RootElement, sevenZip, "x64", new string('C', 64));
    if (review.InstallerType != "wix")
        throw new InvalidOperationException("A hash-matched neutral installer was not eligible for x64.");
}
using (var document = JsonDocument.Parse(sevenZipManifest.Replace(
           "\"InstallerSha256\": \"BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\",",
           "\"InstallerSha256\": \"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\",",
           StringComparison.Ordinal)))
    AssertRejected(() => WinGetPackage.SelectInstaller(document.RootElement, sevenZip, "x64", new string('A', 64)));
using (var document = JsonDocument.Parse(sevenZipManifest.Replace(
           "\"InstallerSha256\": \"BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\",",
           "\"InstallerSha256\": \"BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\", \"Dependencies\": [{ \"PackageIdentifier\": \"Other.App\" }],",
           StringComparison.Ordinal)))
    AssertRejected(() => WinGetPackage.SelectInstaller(document.RootElement, sevenZip, "x64", new string('B', 64)));

var download = WinGetPackage.CreateWingetDownloadInfo("Contoso.FixtureApp", "1.2.3-beta",
    "D:\\downloads\\package", "x64");
var downloadArguments = download.ArgumentList.ToArray();
if (!WinGetPackage.SearchPowerShellScript.Contains("-Source winget", StringComparison.Ordinal) ||
    !downloadArguments.SequenceEqual(new[]
    {
        "download", "--id", "Contoso.FixtureApp", "--exact", "--source", "winget", "--version", "1.2.3-beta",
        "--architecture", "x64", "--download-directory", "D:\\downloads\\package", "--disable-interactivity"
    }) || downloadArguments.Contains("--manifest", StringComparer.OrdinalIgnoreCase) ||
    downloadArguments.Any(argument => argument.Contains("accept", StringComparison.OrdinalIgnoreCase)))
    throw new InvalidOperationException("WinGet search/download did not use an exact named source request without manifest mode or agreement acceptance.");

var downloaded = WinGetPackage.ClassifyDownloadedFiles(
    ["D:\\downloads\\package\\fixture.msi", "D:\\downloads\\package\\Contoso.FixtureApp.installer.yaml"]);
if (downloaded.InstallerPath != "D:\\downloads\\package\\fixture.msi" ||
    downloaded.ManifestFiles.Length != 1 ||
    WinGetPackage.ClassifyDownloadedFiles(
        ["D:\\downloads\\package\\fixture.msi", "D:\\downloads\\package\\not-parseable.yaml"]).ManifestFiles.Length != 1)
    throw new InvalidOperationException("A verified generated manifest was not separated from the installer.");
AssertRejected(() => WinGetPackage.ClassifyDownloadedFiles(
    ["fixture.msi", "sidecar.txt"]));
AssertRejected(() => WinGetPackage.ClassifyDownloadedFiles(
    ["one.msi", "two.msi"]));

AssertManifestRejected(InstallerManifest("""
    , { "Architecture": "x64", "InstallerType": "msi", "InstallerUrl": "https://downloads.example/other.msi", "InstallerSha256": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "InstallerLocale": "en-US" }
    """));
AssertManifestRejected(InstallerManifest("", installerType: "msix"));
AssertManifestRejected(InstallerManifest("", installerUrl: "http://downloads.example/fixture.msi"));
AssertManifestRejected(InstallerManifest("", sha256: "invalid"));
AssertManifestRejected(InstallerManifest("", dependencies: ", \"Dependencies\": { \"PackageDependencies\": [{ \"PackageIdentifier\": \"Other.App\" }] }"));
using (var document = JsonDocument.Parse(InstallerManifest("", installerUrl: "https://downloads.example/current")))
{
    var review = WinGetPackage.SelectInstaller(document.RootElement, selectedPackage, "x64", new string('A', 64));
    if (review.InstallerUrl != "https://downloads.example/current")
        throw new InvalidOperationException("An HTTPS installer URL without a filename was not preserved.");
}

Console.WriteLine("PASS: WinGet manifest selection rejects ambiguity, unsupported metadata, unsafe URLs and invalid hashes");
Console.WriteLine("PASS: downloaded hashes select the exact architecture manifest entry, including 7-Zip Wix MSI");
Console.WriteLine("PASS: WinGet package names reject control characters and enforce the generated server-name limit");
Console.WriteLine("PASS: WinGet uses explicit winget source and inherits root installer metadata");
Console.WriteLine("PASS: WinGet download artifacts allow only manifest YAML beside exactly one installer");
Console.WriteLine("PASS: WinGet command generation supports known installer types and rejects unsafe switches and filenames");

static void AssertRejected(Action action)
{
    try { action(); }
    catch (InvalidDataException) { return; }
    throw new InvalidOperationException("An unsafe or unsupported WinGet installer was accepted.");
}

static void AssertManifestRejected(string json)
{
    using var document = JsonDocument.Parse(json);
    try { WinGetPackage.SelectInstaller(document.RootElement, new("Fixture App", "Contoso.FixtureApp", "1.2.3-beta"),
        "x64", new string('A', 64)); }
    catch (InvalidDataException) { return; }
    throw new InvalidOperationException("An ambiguous or unsafe WinGet manifest was accepted.");
}

static string InstallerManifest(string additionalInstaller = "", string installerType = "msi",
    string installerUrl = "https://downloads.example/fixture.msi",
    string sha256 = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
    string dependencies = "") => $$"""
    {
      "PackageIdentifier": "Contoso.FixtureApp",
      "PackageVersion": "1.2.3-beta",
      "PackageLocale": "en-US"{{dependencies}},
      "Installers": [
        {
          "Architecture": "x64",
          "InstallerType": "{{installerType}}",
          "InstallerUrl": "{{installerUrl}}",
          "InstallerSha256": "{{sha256}}",
          "InstallerLocale": "en-US"
        }{{additionalInstaller}}
      ]
    }
    """;
