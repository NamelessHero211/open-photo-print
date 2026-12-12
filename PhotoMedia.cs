using System;
using System.Collections.Generic;
using System.Drawing.Printing;
using System.IO;
using System.Linq;
using System.Printing;
using System.Printing.Interop;
using System.Runtime.InteropServices;
using System.Xml.Linq;

public static class PhotoMedia
{
    private static readonly XNamespace Psf = "http://schemas.microsoft.com/windows/2003/08/printing/printschemaframework";
    private static readonly XNamespace Psk = "http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords";

    [DllImport("kernel32.dll")] private static extern IntPtr GlobalAlloc(uint flags, UIntPtr bytes);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalLock(IntPtr handle);
    [DllImport("kernel32.dll")] private static extern bool GlobalUnlock(IntPtr handle);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalFree(IntPtr handle);
    [DllImport("kernel32.dll")] private static extern UIntPtr GlobalSize(IntPtr handle);

    private static XName FeatureName(XElement element)
    {
        var value = (string)element.Attribute("name");
        if (String.IsNullOrEmpty(value)) return null;
        int colon = value.IndexOf(':');
        if (colon < 0) return XName.Get(value);
        var ns = element.GetNamespaceOfPrefix(value.Substring(0, colon));
        return ns == null ? null : ns + value.Substring(colon + 1);
    }

    private static XElement FindMedia(XDocument xml)
    {
        return xml.Root.Elements(Psf + "Feature").FirstOrDefault(item => FeatureName(item) == Psk + "PageMediaType");
    }

    private static XDocument ReadCapabilities(PrintQueue queue)
    {
        using (var xml = queue.GetPrintCapabilitiesAsXml()) return XDocument.Load(xml);
    }

    private static string DisplayName(XElement option)
    {
        var display = option.Elements(Psf + "Property").FirstOrDefault(item => FeatureName(item) == Psk + "DisplayName");
        var name = FeatureName(option);
        if (display != null && !String.IsNullOrWhiteSpace(display.Value)) return display.Value.Trim();
        return name == Psk + "Plain" ? "Plain Paper" : name != null ? name.LocalName : null;
    }

    public static string[] List(string printer)
    {
        using (var server = new LocalPrintServer())
        using (var queue = server.GetPrintQueue(printer))
        {
            var media = FindMedia(ReadCapabilities(queue));
            return media == null ? new string[0] : media.Elements(Psf + "Option").Select(DisplayName)
                .Where(name => !String.IsNullOrWhiteSpace(name)).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        }
    }

    private static PrintTicket ReadTicket(PrintTicketConverter converter, PrintDocument job)
    {
        IntPtr handle = job.PrinterSettings.GetHdevmode(job.DefaultPageSettings);
        try
        {
            IntPtr pointer = GlobalLock(handle);
            if (pointer == IntPtr.Zero) throw new InvalidOperationException("Could not read the printer settings.");
            try
            {
                byte[] bytes = new byte[checked((int)GlobalSize(handle).ToUInt64())];
                Marshal.Copy(pointer, bytes, 0, bytes.Length);
                return converter.ConvertDevModeToPrintTicket(bytes, PrintTicketScope.JobScope);
            }
            finally { GlobalUnlock(handle); }
        }
        finally { GlobalFree(handle); }
    }

    private static void WriteMode(PrintDocument job, byte[] bytes)
    {
        IntPtr handle = GlobalAlloc(2, (UIntPtr)bytes.Length);
        if (handle == IntPtr.Zero) throw new OutOfMemoryException();
        try
        {
            IntPtr pointer = GlobalLock(handle);
            if (pointer == IntPtr.Zero) throw new InvalidOperationException("Could not load the printer settings.");
            try { Marshal.Copy(bytes, 0, pointer, bytes.Length); }
            finally { GlobalUnlock(handle); }
            job.PrinterSettings.SetHdevmode(handle);
            job.DefaultPageSettings.SetHdevmode(handle);
        }
        finally { GlobalFree(handle); }
    }

    public static void Apply(PrintDocument job, string mediaName)
    {
        string printer = job.PrinterSettings.PrinterName;
        using (var server = new LocalPrintServer())
        using (var queue = server.GetPrintQueue(printer))
        using (var converter = new PrintTicketConverter(printer, PrintTicketConverter.MaxPrintSchemaVersion))
        {
            var feature = FindMedia(ReadCapabilities(queue));
            var option = feature == null ? null : feature.Elements(Psf + "Option").FirstOrDefault(item =>
                String.Equals(DisplayName(item), mediaName, StringComparison.OrdinalIgnoreCase));
            var media = option == null ? null : FeatureName(option);
            if (media == null) throw new InvalidOperationException("The selected printer does not offer " + mediaName + ".");

            var deltaXml = new XElement(Psf + "PrintTicket",
                new XAttribute("version", "1"),
                new XAttribute(XNamespace.Xmlns + "psf", Psf.NamespaceName),
                new XAttribute(XNamespace.Xmlns + "psk", Psk.NamespaceName),
                new XAttribute(XNamespace.Xmlns + "media", media.NamespaceName),
                new XElement(Psf + "Feature", new XAttribute("name", "psk:PageMediaType"),
                    new XElement(Psf + "Option", new XAttribute("name", "media:" + media.LocalName))));
            PrintTicket delta;
            using (var stream = new MemoryStream())
            {
                deltaXml.Save(stream);
                stream.Position = 0;
                delta = new PrintTicket(stream);
            }

            var result = queue.MergeAndValidatePrintTicket(ReadTicket(converter, job), delta, PrintTicketScope.JobScope);
            byte[] bytes = converter.ConvertPrintTicketToDevMode(result.ValidatedPrintTicket, BaseDevModeType.UserDefault, PrintTicketScope.JobScope);
            var roundTrip = converter.ConvertDevModeToPrintTicket(bytes, PrintTicketScope.JobScope);
            using (var xml = roundTrip.GetXmlStream())
            {
                var selected = FindMedia(XDocument.Load(xml));
                var actual = selected == null ? null : selected.Element(Psf + "Option");
                if (actual == null || FeatureName(actual) != media)
                    throw new InvalidOperationException("The printer rejected " + mediaName + " for the selected page settings. Check the paper size and tray.");
            }
            WriteMode(job, bytes);
        }
    }
}
