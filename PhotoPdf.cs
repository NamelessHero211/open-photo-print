using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;

public static class PhotoPdf
{
    private static void WriteAscii(Stream stream, string value)
    {
        byte[] bytes = Encoding.ASCII.GetBytes(value);
        stream.Write(bytes, 0, bytes.Length);
    }

    private static string Number(long value)
    {
        return value.ToString(CultureInfo.InvariantCulture);
    }

    private static string Points(int hundredths)
    {
        return (hundredths * 0.72M).ToString("0.##", CultureInfo.InvariantCulture);
    }

    private static void BeginObject(Stream file, long[] offsets, int number)
    {
        offsets[number] = file.Position;
        WriteAscii(file, Number(number) + " 0 obj\n");
    }

    private static void WritePage(Stream file, long[] offsets, int index, Bitmap image, Size page, Rectangle placement)
    {
        int pageId = 3 + index * 3;
        int imageId = pageId + 1;
        int contentId = pageId + 2;
        using (var jpeg = new MemoryStream())
        using (var quality = new EncoderParameters(1))
        {
            quality.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 96L);
            var codec = ImageCodecInfo.GetImageEncoders().First(encoder => encoder.FormatID == ImageFormat.Jpeg.Guid);
            image.Save(jpeg, codec, quality);
            jpeg.Position = 0;

            BeginObject(file, offsets, pageId);
            WriteAscii(file, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 " +
                Points(page.Width) + " " + Points(page.Height) + "] /Resources << /XObject << /Photo " +
                Number(imageId) + " 0 R >> >> /Contents " + Number(contentId) + " 0 R >>\nendobj\n");
            BeginObject(file, offsets, imageId);
            WriteAscii(file, String.Format(CultureInfo.InvariantCulture,
                "<< /Type /XObject /Subtype /Image /Width {0} /Height {1} /ColorSpace /DeviceRGB " +
                "/BitsPerComponent 8 /Filter /DCTDecode /Length {2} >>\nstream\n",
                image.Width, image.Height, jpeg.Length));
            jpeg.CopyTo(file);
            WriteAscii(file, "\nendstream\nendobj\n");

            string content = "q\n" + Points(placement.Width) + " 0 0 " + Points(placement.Height) +
                " " + Points(placement.Left) + " " + Points(page.Height - placement.Bottom) +
                " cm\n/Photo Do\nQ\n";
            BeginObject(file, offsets, contentId);
            WriteAscii(file, "<< /Length " + Number(content.Length) + " >>\nstream\n" + content + "endstream\nendobj\n");
        }
    }

    private static void WriteDocument(string path, int pages, Action<Stream, long[], int> writePage)
    {
        if (pages < 1) throw new ArgumentException("Scan at least one page before saving.");
        string temporary = Path.Combine(Path.GetDirectoryName(path), ".photo-" + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write))
            {
                var offsets = new long[checked(3 + pages * 3)];
                WriteAscii(file, "%PDF-1.4\n%");
                file.Write(new byte[] { 0xe2, 0xe3, 0xcf, 0xd3, 10 }, 0, 5);
                BeginObject(file, offsets, 1);
                WriteAscii(file, "<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
                BeginObject(file, offsets, 2);
                WriteAscii(file, "<< /Type /Pages /Kids [");
                for (int i = 0; i < pages; i++) WriteAscii(file, Number(3 + i * 3) + " 0 R ");
                WriteAscii(file, "] /Count " + Number(pages) + " >>\nendobj\n");
                for (int i = 0; i < pages; i++) writePage(file, offsets, i);

                long xref = file.Position;
                WriteAscii(file, "xref\n0 " + Number(offsets.Length) + "\n0000000000 65535 f \n");
                for (int i = 1; i < offsets.Length; i++)
                    WriteAscii(file, offsets[i].ToString("D10", CultureInfo.InvariantCulture) + " 00000 n \n");
                WriteAscii(file, "trailer\n<< /Size " + Number(offsets.Length) + " /Root 1 0 R >>\nstartxref\n" +
                    Number(xref) + "\n%%EOF\n");
            }

            if (File.Exists(path)) File.Replace(temporary, path, null);
            else File.Move(temporary, path);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    public static void Save(string path, Bitmap image, Size page, Rectangle placement)
    {
        WriteDocument(path, 1, (file, offsets, i) => WritePage(file, offsets, i, image, page, placement));
    }

    public static void SaveScans(string path, string[] scans, int dpi)
    {
        WriteDocument(path, scans.Length, (file, offsets, index) =>
        {
            using (var source = Image.FromFile(scans[index], true))
            using (var image = new Bitmap(source.Width, source.Height, PixelFormat.Format24bppRgb))
            {
                double xDpi = dpi > 0 ? dpi : source.HorizontalResolution > 0 ? source.HorizontalResolution : 300;
                double yDpi = dpi > 0 ? dpi : source.VerticalResolution > 0 ? source.VerticalResolution : 300;
                int width = Math.Max(1, (int)Math.Round(source.Width * 100.0 / xDpi));
                int height = Math.Max(1, (int)Math.Round(source.Height * 100.0 / yDpi));
                using (var graphics = Graphics.FromImage(image))
                {
                    graphics.Clear(Color.White);
                    var pixels = new Rectangle(0, 0, image.Width, image.Height);
                    graphics.DrawImage(source, pixels, 0, 0, source.Width, source.Height, GraphicsUnit.Pixel);
                }
                WritePage(file, offsets, index, image, new Size(width, height), new Rectangle(0, 0, width, height));
            }
        });
    }
}
