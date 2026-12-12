using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public sealed class PhotoTone
{
    public int Exposure, Contrast, Highlights, Shadows, Whites, Blacks;
    public int Temperature, Tint, Vibrance, Saturation, Clarity, Grain;

    public int Dehaze, Fade, Sharpen, LuminanceNoise, ColorNoise;
    public int HighlightHue, HighlightSaturation, ShadowHue, ShadowSaturation, Balance;
    public int RadialBlur, FullBlur, VignetteAmount, VignetteMidpoint = 50;

    private static double Luma(byte[] pixels, int i)
    {
        return (pixels[i + 2] * .2126 + pixels[i + 1] * .7152 + pixels[i] * .0722) / 255;
    }

    private static byte ToByte(double value)
    {
        return (byte)Math.Round(Math.Max(0, Math.Min(1, value)) * 255);
    }

    private static double Clamp(double value)
    {
        return Math.Max(0, Math.Min(1, value));
    }

    private static double Mix(double from, double to, double amount)
    {
        return from + (to - from) * amount;
    }

    private static Color ToneColor(int hue)
    {
        double h = hue % 360 / 60.0;
        int mid = (int)Math.Round(255 * (1 - Math.Abs(h % 2 - 1)));
        switch ((int)h)
        {
            case 0: return Color.FromArgb(255, mid, 0);
            case 1: return Color.FromArgb(mid, 255, 0);
            case 2: return Color.FromArgb(0, 255, mid);
            case 3: return Color.FromArgb(0, mid, 255);
            case 4: return Color.FromArgb(mid, 0, 255);
            default: return Color.FromArgb(255, 0, mid);
        }
    }

    private static void BoxPass(byte[] source, byte[] target, int lines, int length,
        int lineStep, int pixelStep, int radius)
    {
        int samples = 2 * radius + 1;
        for (int line = 0; line < lines; line++)
        {
            int start = line * lineStep;
            int alpha = 0, blue = 0, green = 0, red = 0;
            for (int n = -radius; n <= radius; n++)
            {
                int p = start + Math.Max(0, Math.Min(length - 1, n)) * pixelStep;
                int a = source[p + 3];
                alpha += a;
                blue += source[p] * a;
                green += source[p + 1] * a;
                red += source[p + 2] * a;
            }
            for (int n = 0; n < length; n++)
            {
                int p = start + n * pixelStep;
                if (alpha != 0)
                {
                    target[p] = (byte)(blue / alpha);
                    target[p + 1] = (byte)(green / alpha);
                    target[p + 2] = (byte)(red / alpha);
                }
                target[p + 3] = (byte)(alpha / samples);

                int take = start + Math.Max(0, n - radius) * pixelStep;
                int add = start + Math.Min(length - 1, n + radius + 1) * pixelStep;
                int outgoing = source[take + 3], incoming = source[add + 3];
                alpha += incoming - outgoing;
                blue += source[add] * incoming - source[take] * outgoing;
                green += source[add + 1] * incoming - source[take + 1] * outgoing;
                red += source[add + 2] * incoming - source[take + 2] * outgoing;
            }
        }
    }

    private static byte[] Blur(byte[] input, int width, int height, int stride, int radius)
    {
        var scratch = new byte[input.Length];
        var smoothed = new byte[input.Length];
        BoxPass(input, scratch, height, width, stride, 4, radius);
        BoxPass(scratch, smoothed, width, height, 4, stride, radius);
        return smoothed;
    }

    public void Apply(Bitmap bitmap)
    {
        var area = new Rectangle(0, 0, bitmap.Width, bitmap.Height);
        var data = bitmap.LockBits(area, ImageLockMode.ReadWrite, PixelFormat.Format32bppArgb);
        try
        {
            int stride = data.Stride;
            var original = new byte[checked(stride * bitmap.Height)];
            Marshal.Copy(data.Scan0, original, 0, original.Length);
            var output = (byte[])original.Clone();
            double exposureGain = Math.Pow(2, Exposure / 50.0);
            double contrastGain = 1 + Contrast / 100.0;
            int radius = Math.Max(1, Math.Min(bitmap.Width, bitmap.Height) / 140);
            bool useDetails = Sharpen != 0 || LuminanceNoise != 0 || ColorNoise != 0;
            byte[] detail = useDetails ? Blur(original, bitmap.Width, bitmap.Height, stride, 1) : null;
            double blurStrength = Math.Max(FullBlur, RadialBlur) / 100.0;
            byte[] softened = blurStrength > 0 ? Blur(original, bitmap.Width, bitmap.Height, stride,
                Math.Max(1, (int)Math.Round(Math.Min(bitmap.Width, bitmap.Height) * .035 * blurStrength))) : null;
            Color lightColor = ToneColor(HighlightHue);
            Color darkColor = ToneColor(ShadowHue);
            double lightLum = (lightColor.R * .2126 + lightColor.G * .7152 + lightColor.B * .0722) / 255;
            double darkLum = (darkColor.R * .2126 + darkColor.G * .7152 + darkColor.B * .0722) / 255;
            double toneBalance =  .5 - Balance / 250.0;
            double tint = Tint / 500.0;
            double warmth = Temperature / 400.0;
            for (int y = 0; y < bitmap.Height; y++)
            {
                for (int x = 0; x < bitmap.Width; x++)
                {
                    int i = y * stride + x * 4;
                    if (original[i + 3] == 0) continue;
                    double b = original[i] / 255.0;
                    double g = original[i + 1] / 255.0;
                    double r = original[i + 2] / 255.0;
                    double lum = Luma(original, i);
                    if (useDetails)
                    {
                        double neighboringLum = Luma(detail, i);
                        double correction = (lum - neighboringLum) * (Sharpen - LuminanceNoise) / 100.0;
                        double colorSmoothing = ColorNoise / 100.0;
                        b = Mix(b, detail[i] / 255.0 + lum - neighboringLum, colorSmoothing) + correction;
                        g = Mix(g, detail[i + 1] / 255.0 + lum - neighboringLum, colorSmoothing) + correction;
                        r = Mix(r, detail[i + 2] / 255.0 + lum - neighboringLum, colorSmoothing) + correction;
                        lum += correction;
                    }

                    double edge = 0;
                    if (softened != null || VignetteAmount != 0)
                    {
                        double nx = (2 * x + 1.0) / bitmap.Width - 1;
                        double ny = (2 * y + 1.0) / bitmap.Height - 1;
                        edge = Clamp(Math.Sqrt(nx * nx + ny * ny));
                    }
                    if (softened != null)
                    {
                        double amount = Clamp(FullBlur / 100.0 + RadialBlur / 100.0 * edge * edge);
                        b = Mix(b, softened[i] / 255.0, amount);
                        g = Mix(g, softened[i + 1] / 255.0, amount);
                        r = Mix(r, softened[i + 2] / 255.0, amount);
                        lum = Mix(lum, Luma(softened, i), amount);
                    }

                    lum = Clamp(lum);
                    double dark = 1 - lum;
                    double zoneShift = .48 * (Highlights / 100.0 * lum * lum * dark +
                        Shadows / 100.0 * dark * dark * lum) +
                        .35 * (Whites / 100.0 * lum * lum * lum * lum +
                        Blacks / 100.0 * dark * dark * dark * dark);

                    double localShift = 0;
                    if (Clarity != 0)
                    {
                        int left = y * stride + Math.Max(0, x - radius) * 4;
                        int right = y * stride + Math.Min(bitmap.Width - 1, x + radius) * 4;
                        int above = Math.Max(0, y - radius) * stride + x * 4;
                        int below = Math.Min(bitmap.Height - 1, y + radius) * stride + x * 4;
                        double nearby = (Luma(original, left) + Luma(original, right) +
                            Luma(original, above) + Luma(original, below)) / 4;
                        localShift = (lum - nearby) * Clarity / 100.0;
                    }

                    double noise = 0;
                    if (Grain != 0)
                    {
                        uint sample = unchecked((uint)(x * 374761393 + y * 668265263));
                        sample = unchecked((sample ^ (sample >> 13)) * 1274126177U);
                        noise = (((sample ^ (sample >> 16)) & 255) / 255.0 - .5) * Grain / 500.0;
                    }

                    double spread = Math.Max(r, Math.Max(g, b)) - Math.Min(r, Math.Min(g, b));
                    double chroma = Math.Max(0, 1 + Saturation / 100.0 + Vibrance / 100.0 * (1 - spread));
                    double tone = (lum * exposureGain - .5) * contrastGain + .5 + zoneShift + localShift + noise;
                    double haze = Dehaze / 100.0;
                    tone = (tone - .55) * (1 + .65 * haze) + .55;
                    chroma *= 1 + .24 * haze;
                    tone = Mix(tone, .77, Fade / 270.0);

                    double highlightWeight = Clamp((lum - toneBalance) / (1 - toneBalance)) * HighlightSaturation / 200.0;
                    double shadowWeight = Clamp((toneBalance - lum) / toneBalance) * ShadowSaturation / 200.0;
                    double midpoint = VignetteMidpoint / 105.0;
                    double ring = Clamp((edge - midpoint) / (1 - midpoint));
                    double vignette = VignetteAmount / 100.0 * ring * ring * (3 - 2 * ring);
                    double edgeTarget = vignette < 0 ? 0 : 1;
                    output[i] = ToByte(Mix(tone + (b - lum) * chroma * exposureGain - warmth + tint / 2 +
                        (lightColor.B / 255.0 - lightLum) * highlightWeight +
                        (darkColor.B / 255.0 - darkLum) * shadowWeight, edgeTarget, Math.Abs(vignette)));
                    output[i + 1] = ToByte(Mix(tone + (g - lum) * chroma * exposureGain - tint +
                        (lightColor.G / 255.0 - lightLum) * highlightWeight +
                        (darkColor.G / 255.0 - darkLum) * shadowWeight, edgeTarget, Math.Abs(vignette)));
                    output[i + 2] = ToByte(Mix(tone + (r - lum) * chroma * exposureGain + warmth + tint / 2 +
                        (lightColor.R / 255.0 - lightLum) * highlightWeight +
                        (darkColor.R / 255.0 - darkLum) * shadowWeight, edgeTarget, Math.Abs(vignette)));
                }
            }
            Marshal.Copy(output, 0, data.Scan0, output.Length);
        }
        finally { bitmap.UnlockBits(data); }
    }
}
