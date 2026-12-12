#!/usr/bin/env python3
"""Office Suite Print desktop application for Fedora."""
import json
import os
from pathlib import Path
from queue import Empty, Queue
import sys
from tempfile import TemporaryDirectory
from threading import Thread
import tkinter as tk
from tkinter import colorchooser, filedialog, messagebox, simpledialog, ttk
from urllib.parse import quote
import webbrowser

from PIL import Image, ImageDraw, ImageFont, ImageOps, ImageTk

import services as svc
import printer_status as printing

APP = "Office Suite Print"
IMAGE_TYPES = [("Photos", "*.jpg *.jpeg *.png *.bmp *.tif *.tiff *.webp"), ("All files", "*")]
PROVIDERS = {
    "Proton Drive": "https://drive.proton.me/",
    "Google Drive": "https://drive.google.com/",
    "OneDrive": "https://onedrive.live.com/",
    "Dropbox": "https://www.dropbox.com/home",
    "Box": "https://app.box.com/",
    "iCloud Drive": "https://www.icloud.com/iclouddrive/",
}
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "office-suite-print" / "cloud.json"


def show_error(parent, label, error):
    messagebox.showerror(label, str(error), parent=parent)


def run_in_background(window, work, done, failed):
    result = Queue()

    def run():
        try:
            result.put((True, work()))
        except Exception as error:
            result.put((False, error))

    def check():
        try:
            ok, value = result.get_nowait()
        except Empty:
            if window.winfo_exists():
                window.after(80, check)
            return
        if window.winfo_exists():
            (done if ok else failed)(value)

    Thread(target=run, daemon=True).start()
    window.after(80, check)


def show_image(label, image, maximum):
    preview = image.copy()
    preview.thumbnail(maximum, Image.Resampling.LANCZOS)
    label.photo = ImageTk.PhotoImage(preview, master=label)
    label.configure(image=label.photo, text="")


def button_row(parent, actions):
    bar = ttk.Frame(parent)
    bar.pack(fill="x", pady=8)
    for name, call in actions:
        ttk.Button(bar, text=name, command=call).pack(side="left", padx=(0, 6))
    return bar


def dropdown(parent, label, choices, value):
    ttk.Label(parent, text=label).pack(anchor="w", pady=(8, 2))
    widget = ttk.Combobox(parent, textvariable=value, values=choices, state="readonly")
    widget.pack(fill="x")
    return widget


def preview_window(owner, image, name):
    window = tk.Toplevel(owner)
    window.title(name)
    label = ttk.Label(window, padding=12)
    label.pack()
    show_image(label, image, (760, 630))


class PrintSettings:
    def __init__(self, owner, printer, file):
        self.window = window = tk.Toplevel(owner)
        window.title("Print Document")
        panel = ttk.Frame(window, padding=20)
        panel.pack(fill="both", expand=True)
        ttk.Label(panel, text=Path(file).name, wraplength=360).pack(anchor="w")
        ttk.Label(panel, text=printer or "No printer selected").pack(anchor="w")
        self.count = tk.IntVar(window, 1)
        ttk.Label(panel, text="Copies").pack(anchor="w", pady=(8, 2))
        ttk.Spinbox(panel, textvariable=self.count, from_=1, to=999, width=6).pack(anchor="w")
        self.options = {}
        try:
            choices = svc.printer_choices(printer)
        except RuntimeError as error:
            ttk.Label(panel, text=str(error), wraplength=360).pack(anchor="w")
            choices = {}
        for key, title in (("PageSize", "Paper size"), ("MediaType", "Media type"), ("InputSlot", "Paper source"),
                           ("PrintQuality", "Quality"), ("Duplex", "Two-sided printing"), ("ColorModel", "Color")):
            if choices.get(key):
                self.options[key] = setting = tk.StringVar(window, "Printer default")
                dropdown(panel, title, ["Printer default", *choices[key]], setting)
        button_row(panel, [("Print", lambda: self.print(printer, file)), ("Cancel", window.destroy)])

    def print(self, printer, file):
        try:
            count = self.count.get()
            if not 1 <= count <= 999:
                raise ValueError("Enter a copy count from 1 to 999.")
            options = {key: value.get() for key, value in self.options.items() if value.get() != "Printer default"}
            job = svc.submit(printer, file, count, options)
            messagebox.showinfo("Print Document", job or "Print job submitted.", parent=self.window)
            self.window.destroy()
        except (RuntimeError, ValueError, tk.TclError) as error:
            show_error(self.window, "Print Document", error)


class ScannerWindow:
    def __init__(self, owner, folder):
        self.window = window = tk.Toplevel(owner)
        window.title("Scan · " + APP)
        window.geometry("890x640")
        window.minsize(680, 460)
        window.protocol("WM_DELETE_WINDOW", self.close)
        self.temp = TemporaryDirectory(prefix="office-suite-scan-")
        window.bind("<Destroy>", self.destroyed, add=True)
        self.folder = folder
        self.pages = []
        self.devices = []
        self.busy = False
        self.dpi = tk.StringVar(window, "300")
        header = ttk.Frame(window, padding=(16, 12))
        header.pack(fill="x")
        self.device = ttk.Combobox(header, state="readonly", width=38)
        self.device.pack(side="left")
        self.reload_button = ttk.Button(header, text="Find scanners", command=self.reload)
        self.reload_button.pack(side="left", padx=6)
        ttk.Label(header, text="DPI").pack(side="left", padx=(8, 4))
        self.dpi_box = ttk.Combobox(header, textvariable=self.dpi, values=("150", "300", "600"),
                                     width=5, state="readonly")
        self.dpi_box.pack(side="left")
        self.scan_button = ttk.Button(header, text="Scan page", command=self.acquire)
        self.scan_button.pack(side="right")
        body = ttk.Frame(window, padding=(16, 0))
        body.pack(fill="both", expand=True)
        sidebar = ttk.Frame(body)
        sidebar.pack(side="left", fill="y", padx=(0, 12))
        ttk.Label(sidebar, text="Pages in PDF order").pack(anchor="w", pady=(0, 6))
        self.list = tk.Listbox(sidebar, width=18, exportselection=False)
        self.list.pack(fill="both", expand=True)
        self.list.bind("<<ListboxSelect>>", lambda _: self.refresh_preview())
        self.up = ttk.Button(sidebar, text="Move up", command=lambda: self.move(-1))
        self.down = ttk.Button(sidebar, text="Move down", command=lambda: self.move(1))
        self.delete = ttk.Button(sidebar, text="Delete selected page", command=self.remove)
        for control in (self.up, self.down, self.delete):
            control.pack(fill="x", pady=(6, 0))
        self.preview = ttk.Label(body, text="Scan a page to preview it here", anchor="center", relief="sunken")
        self.preview.pack(fill="both", expand=True)
        self.preview.bind("<Configure>", self.resize_preview)
        self.status = tk.StringVar(window)
        footer = ttk.Frame(window, padding=16)
        footer.pack(fill="x")
        ttk.Label(footer, textvariable=self.status, wraplength=310).pack(side="left")
        self.save = ttk.Button(footer, text="Save PDF", command=self.save_pdf)
        self.save.pack(side="right")
        self.save_image = ttk.Button(footer, text="Save selected image", command=self.export_image)
        self.save_image.pack(side="right", padx=8)
        self.reload()

    def destroyed(self, event):
        if event.widget == self.window:
            self.temp.cleanup()

    def close(self):
        if self.busy:
            return
        if self.pages and not messagebox.askyesno("Close Scan", "Discard the scanned pages?", parent=self.window):
            return
        self.window.destroy()

    def reload(self):
        self.set_busy(True, "Looking for scanners…")

        def done(devices):
            self.devices = devices
            self.device.configure(values=[device[1] for device in devices])
            if devices:
                self.device.current(0)
            else:
                self.device.set("")
            self.set_busy(False, "Select a scanner and place a page on the glass." if devices else "No SANE scanner found.")

        run_in_background(self.window, svc.scanners, done, self.failed)

    def failed(self, error):
        self.set_busy(False, "Ready to retry")
        show_error(self.window, "Scan", error)

    def set_busy(self, busy, text):
        self.busy = busy
        self.status.set(text)
        self.reload_button.configure(state="disabled" if busy or self.pages else "normal")
        self.device.configure(state="disabled" if busy or self.pages else "readonly")
        self.dpi_box.configure(state="disabled" if busy or self.pages else "readonly")
        self.scan_button.configure(state="normal" if self.devices and not busy else "disabled")
        self.refresh_buttons()

    def acquire(self):
        index = self.device.current()
        if not 0 <= index < len(self.devices):
            return
        device = self.devices[index][0]
        dpi = int(self.dpi.get())
        from uuid import uuid4
        path = Path(self.temp.name) / (uuid4().hex + ".png")
        self.set_busy(True, "Scanning…")

        def done(_):
            self.pages.append(path)
            self.refresh_list(len(self.pages) - 1)
            self.set_busy(False, f"{len(self.pages)} page(s) scanned")

        run_in_background(self.window, lambda: svc.scan_page(device, path, dpi), done, self.failed)

    def selection(self):
        current = self.list.curselection()
        return current[0] if current else -1

    def refresh_buttons(self):
        index = self.selection()
        controls = {self.up: index > 0, self.down: 0 <= index < len(self.pages) - 1,
                    self.delete: index >= 0, self.save_image: index >= 0, self.save: bool(self.pages)}
        for control, enabled in controls.items():
            control.configure(state="normal" if enabled and not self.busy else "disabled")

    def refresh_list(self, select):
        self.list.delete(0, "end")
        for number in range(1, len(self.pages) + 1):
            self.list.insert("end", f"Page {number}")
        if self.pages:
            select = min(select, len(self.pages) - 1)
            self.list.selection_set(select)
            self.list.see(select)
        self.refresh_preview()

    def resize_preview(self, _):
        if self.selection() >= 0:
            self.refresh_preview()

    def refresh_preview(self):
        index = self.selection()
        if 0 <= index < len(self.pages):
            try:
                with Image.open(self.pages[index]) as image:
                    size = (max(1, self.preview.winfo_width() - 10), max(1, self.preview.winfo_height() - 10))
                    show_image(self.preview, image, size)
            except OSError as error:
                self.preview.configure(image="", text=str(error))
        else:
            self.preview.configure(image="", text="Scan a page to preview it here")
        self.refresh_buttons()

    def move(self, step):
        index = self.selection()
        target = index + step
        if 0 <= index < len(self.pages) and 0 <= target < len(self.pages):
            self.pages[index], self.pages[target] = self.pages[target], self.pages[index]
            self.refresh_list(target)

    def remove(self):
        index = self.selection()
        if index >= 0:
            try:
                self.pages[index].unlink()
                del self.pages[index]
                self.refresh_list(index)
                self.set_busy(False, f"{len(self.pages)} page(s) scanned")
            except OSError as error:
                show_error(self.window, "Delete selected page", error)

    def save_pdf(self):
        destination = filedialog.asksaveasfilename(parent=self.window, initialdir=self.folder, defaultextension=".pdf",
                                                   filetypes=[("PDF document", "*.pdf")])
        if destination:
            pages = list(self.pages)
            dpi = int(self.dpi.get())
            self.set_busy(True, "Saving PDF…")
            run_in_background(self.window, lambda: svc.save_scan_pdf(destination, pages, dpi),
                              lambda _: self.set_busy(False, f"Saved {len(pages)} page(s)"), self.failed)

    def export_image(self):
        index = self.selection()
        if index < 0:
            return
        destination = filedialog.asksaveasfilename(parent=self.window, initialdir=self.folder, defaultextension=".png",
                                                   filetypes=[("PNG image", "*.png")])
        if destination:
            try:
                Path(destination).write_bytes(self.pages[index].read_bytes())
                self.status.set("Saved image")
            except OSError as error:
                show_error(self.window, "Save selected image", error)

class PhotoEditor:
    RATIOS = {"Original": 0, "Square": 1, "4 × 6 portrait": 2 / 3, "6 × 4 landscape": 3 / 2,
              "5 × 7 portrait": 5 / 7, "7 × 5 landscape": 7 / 5, "16:9": 16 / 9, "9:16": 9 / 16}

    def __init__(self, owner, printer, filename):
        with Image.open(filename) as source:
            self.original = ImageOps.exif_transpose(source).copy()
        self.source = self.original.copy()
        self.filename, self.printer = Path(filename), printer
        self.window = window = tk.Toplevel(owner)
        window.title(f"{self.filename.name} — {APP}")
        window.geometry("1010x680")
        window.minsize(680, 450)
        self.ratio = tk.StringVar(window, "Original")
        self.gray = tk.BooleanVar(window)
        self.effects = {name: tk.DoubleVar(window, 1) for name in ("Brightness", "Contrast", "Saturation", "Sharpen")}
        self.straighten = tk.DoubleVar(window)
        self.paper = tk.StringVar(window, "A4")
        self.landscape = tk.BooleanVar(window)
        self.media = tk.StringVar(window, "Printer default")
        self.tool = tk.StringVar(window, "Pen")
        self.ink = "#2582df"
        self.marks, self.draft = [], None
        self.preview_job = None
        self.canvas_rect = (0, 0, 1, 1)

        menu = ttk.Frame(window, padding=(10, 4))
        menu.pack(fill="x")
        button_row(menu, [("Print preview", self.preview_pdf), ("Print", self.print_photo),
                          ("Save a copy", self.save_image), ("Save as PDF", self.save_pdf), ("Reset", self.reset)])
        body = ttk.Frame(window)
        body.pack(fill="both", expand=True)
        tabs = ttk.Notebook(body, width=275)
        tabs.pack(side="left", fill="y", padx=(10, 6), pady=6)
        self.canvas = tk.Canvas(body, background="#233743", highlightthickness=0)
        self.canvas.pack(fill="both", expand=True)
        self.canvas.bind("<Configure>", lambda _: self.schedule_preview())
        self.canvas.bind("<Button-1>", self.start_mark)
        self.canvas.bind("<B1-Motion>", self.move_mark)
        self.canvas.bind("<ButtonRelease-1>", self.end_mark)
        effects, crop, markup, media = [ttk.Frame(tabs, padding=12) for _ in range(4)]
        for title, pane in zip(("Effects", "Crop", "Mark Up", "Media Type"), (effects, crop, markup, media)):
            tabs.add(pane, text=title)
        self.tabs, self.markup = tabs, markup
        for name, value in self.effects.items():
            ttk.Label(effects, text=name).pack(anchor="w", pady=(8, 0))
            ttk.Scale(effects, from_=0, to=2, variable=value, command=lambda _: self.schedule_preview()).pack(fill="x")
        ttk.Checkbutton(effects, text="Grayscale", variable=self.gray, command=self.schedule_preview).pack(anchor="w", pady=8)
        ratio = dropdown(crop, "Crop ratio", list(self.RATIOS), self.ratio)
        ratio.bind("<<ComboboxSelected>>", lambda _: self.schedule_preview())
        ttk.Label(crop, text="Straighten").pack(anchor="w", pady=(8, 0))
        ttk.Scale(crop, from_=-30, to=30, variable=self.straighten, command=lambda _: self.schedule_preview()).pack(fill="x")
        button_row(crop, [("Rotate left", lambda: self.transform(Image.Transpose.ROTATE_90)),
                         ("Rotate right", lambda: self.transform(Image.Transpose.ROTATE_270))])
        button_row(crop, [("Flip horizontal", lambda: self.transform(Image.Transpose.FLIP_LEFT_RIGHT)),
                         ("Flip vertical", lambda: self.transform(Image.Transpose.FLIP_TOP_BOTTOM))])
        dropdown(markup, "Tool", ("Pen", "Highlighter", "Box", "Ellipse", "Line", "Text"), self.tool)
        button_row(markup, [("Color", self.choose_color), ("Undo mark", self.undo_mark)])
        ttk.Label(markup, text="Drag on the photo to draw. For text, click where you want to place it.",
                  wraplength=180).pack(anchor="w", pady=6)
        dropdown(media, "Paper size", list(svc.PAPER), self.paper)
        ttk.Checkbutton(media, text="Landscape", variable=self.landscape).pack(anchor="w", pady=6)
        try:
            types = svc.printer_choices(printer).get("MediaType", [])
        except RuntimeError:
            types = []
        dropdown(media, "Printer media type", ["Printer default", *types], self.media)
        ttk.Label(media, text=printer or "Select a printer on the dashboard before printing.",
                  wraplength=190).pack(anchor="w", pady=8)

    def transform(self, operation):
        self.source = self.source.transpose(operation)
        self.schedule_preview()

    def reset(self):
        self.source = self.original.copy()
        self.ratio.set("Original")
        self.straighten.set(0)
        self.gray.set(False)
        for value in self.effects.values():
            value.set(1)
        self.marks.clear()
        self.schedule_preview()

    def choose_color(self):
        color = colorchooser.askcolor(self.ink, parent=self.window)[1]
        if color:
            self.ink = color

    def undo_mark(self):
        if self.marks:
            self.marks.pop()
            self.schedule_preview()

    def point(self, event):
        x, y, w, h = self.canvas_rect
        return max(0, min(1, (event.x - x) / w)), max(0, min(1, (event.y - y) / h))

    def start_mark(self, event):
        if self.tabs.select() != str(self.markup):
            return
        x, y, w, h = self.canvas_rect
        if not (x <= event.x < x + w and y <= event.y < y + h):
            return
        tool, point = self.tool.get(), self.point(event)
        if tool == "Text":
            text = simpledialog.askstring("Add text", "Text to place", parent=self.window)
            if text:
                self.marks.append((tool, self.ink, [point], text))
        else:
            self.draft = (tool, self.ink, [point, point], "")
        self.schedule_preview()

    def move_mark(self, event):
        if self.draft:
            tool, _, points, _ = self.draft
            if tool in ("Pen", "Highlighter"):
                points.append(self.point(event))
            else:
                points[-1] = self.point(event)
            self.schedule_preview()

    def end_mark(self, event):
        if self.draft:
            self.move_mark(event)
            self.marks.append(self.draft)
            self.draft = None
            self.schedule_preview()

    def rendered(self, maximum=None):
        image = svc.center_crop(self.source, self.RATIOS[self.ratio.get()])
        if maximum:
            image.thumbnail(maximum, Image.Resampling.LANCZOS)
        angle = self.straighten.get()
        if abs(angle) > 0.01:
            from math import cos, radians, sin
            value = radians(abs(angle))
            zoom = cos(value) + sin(value) * max(image.width / image.height, image.height / image.width)
            image = image.resize((round(image.width * zoom), round(image.height * zoom)), Image.Resampling.BICUBIC)
            turned = image.rotate(angle, Image.Resampling.BICUBIC)
            width = round(image.width / zoom)
            height = round(image.height / zoom)
            x, y = (turned.width - width) // 2, (turned.height - height) // 2
            image = turned.crop((x, y, x + width, y + height))
        image = svc.adjust(image, *(value.get() for value in self.effects.values()), self.gray.get())
        draw = ImageDraw.Draw(image, "RGBA")
        thickness = max(1, min(image.size) // 90)
        marks = self.marks + ([self.draft] if self.draft else [])
        for tool, color, points, text in marks:
            coords = [(round(x * (image.width - 1)), round(y * (image.height - 1))) for x, y in points]
            if tool == "Text":
                try:
                    font = ImageFont.truetype("DejaVuSans.ttf", max(9, thickness * 5))
                except OSError:
                    font = ImageFont.load_default()
                draw.text(coords[0], text, font=font, fill=color, stroke_width=1, stroke_fill="#222222")
            elif tool in ("Pen", "Line", "Highlighter"):
                if tool == "Highlighter":
                    draw.line(coords, fill=(255, 214, 30, 100), width=thickness * 4, joint="curve")
                else:
                    draw.line(coords, fill=color, width=thickness, joint="curve")
            else:
                (x1, y1), (x2, y2) = coords
                bounds = (min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2))
                shape = draw.rectangle if tool == "Box" else draw.ellipse
                shape(bounds, outline=color, width=thickness)
        return image

    def schedule_preview(self):
        if self.preview_job is not None:
            self.window.after_cancel(self.preview_job)
        self.preview_job = self.window.after(45, self.draw_preview)

    def draw_preview(self):
        self.preview_job = None
        width, height = self.canvas.winfo_width(), self.canvas.winfo_height()
        image = self.rendered((max(1, width - 16), max(1, height - 16)))
        x, y = (width - image.width) // 2, (height - image.height) // 2
        self.canvas_rect = (x, y, image.width, image.height)
        self.canvas.photo = ImageTk.PhotoImage(image, master=self.canvas)
        self.canvas.delete("all")
        self.canvas.create_image(x, y, anchor="nw", image=self.canvas.photo)

    def page(self, dpi):
        return svc.print_page(self.rendered(), self.paper.get(), self.landscape.get(), dpi=dpi)

    def preview_pdf(self):
        preview_window(self.window, self.page(85), "Print preview")

    def save_image(self):
        path = filedialog.asksaveasfilename(parent=self.window, defaultextension=".png",
                                            initialfile=self.filename.stem + "-edited.png",
                                            filetypes=[("PNG image", "*.png")])
        if path:
            try:
                if Path(path).resolve() == self.filename.resolve():
                    raise ValueError("Choose a different filename to preserve the source photo.")
                self.rendered().save(path, format="PNG")
            except (OSError, ValueError) as error:
                show_error(self.window, "Save a copy", error)

    def save_pdf(self):
        path = filedialog.asksaveasfilename(parent=self.window, defaultextension=".pdf",
                                            initialfile=self.filename.stem + ".pdf",
                                            filetypes=[("PDF document", "*.pdf")])
        if path:
            try:
                svc.write_pdf(path, [self.page(300)], 300)
            except (OSError, ValueError) as error:
                show_error(self.window, "Save as PDF", error)

    def print_photo(self):
        try:
            if not self.printer:
                raise ValueError("Select a printer on the dashboard.")
            if not messagebox.askyesno("Print Photo", f"Print this photo on {self.printer}?", parent=self.window):
                return
            options = {"media": svc.PAPER_MEDIA[self.paper.get()], "print-scaling": "none"}
            if self.media.get() != "Printer default":
                options["MediaType"] = self.media.get()
            with TemporaryDirectory(prefix="office-suite-print-") as tmp:
                path = Path(tmp) / "photo.pdf"
                svc.write_pdf(path, [self.page(300)], 300)
                job = svc.submit(self.printer, path, options=options)
            messagebox.showinfo("Print Photo", job or "Print job submitted.", parent=self.window)
        except (OSError, RuntimeError, ValueError) as error:
            show_error(self.window, "Print Photo", error)

class QueueWindow:
    def __init__(self, owner, printer):
        self.printer = printer
        self.window = window = tk.Toplevel(owner)
        window.title(f"Print queue · {printer}")
        window.geometry("715x355")
        self.active = False
        self.timer = None
        panel = ttk.Frame(window, padding=16)
        panel.pack(fill="both", expand=True)
        self.jobs = ttk.Treeview(panel, columns=("job", "owner", "bytes", "submitted"), show="headings")
        for column, label, width in (("job", "Job", 155), ("owner", "Owner", 110),
                                     ("bytes", "Bytes", 80), ("submitted", "Submitted", 235)):
            self.jobs.heading(column, text=label)
            self.jobs.column(column, width=width, minwidth=60)
        self.jobs.pack(fill="both", expand=True)
        footer = ttk.Frame(panel)
        footer.pack(fill="x", pady=(10, 0))
        self.status = tk.StringVar(window)
        ttk.Label(footer, textvariable=self.status, wraplength=480).pack(side="left")
        ttk.Button(footer, text="Refresh", command=self.refresh).pack(side="right")
        window.protocol("WM_DELETE_WINDOW", self.close)
        self.refresh()

    def refresh(self):
        if self.timer:
            self.window.after_cancel(self.timer)
            self.timer = None
        if self.active:
            return
        self.active = True
        self.status.set("Checking pending jobs…")
        run_in_background(self.window, lambda: printing.pending_jobs(self.printer), self.display, self.failed)

    def finish(self, message):
        self.active = False
        self.status.set(message)
        self.timer = self.window.after(5000, self.refresh)

    def display(self, rows):
        self.jobs.delete(*self.jobs.get_children())
        for row in rows:
            self.jobs.insert("", "end", values=row)
        self.finish(f"{len(rows)} pending job(s)" if rows else "No pending jobs")

    def failed(self, error):
        self.finish(str(error))

    def close(self):
        if self.timer:
            self.window.after_cancel(self.timer)
        self.window.destroy()


class Dashboard:
    def __init__(self, window):
        self.window = window
        self.queues = {}
        self.printer = tk.StringVar(window)
        self.status = tk.StringVar(window, "Looking for printers…")
        self.ink = tk.StringVar(window, "Ink levels unavailable")
        self.ink_pending = set()
        self.address_file = CONFIG.with_name("printer-addresses.json")
        self.ink_addresses = {}
        try:
            saved_addresses = json.loads(self.address_file.read_text(encoding="utf-8"))
            self.ink_addresses = {name: address for name, address in saved_addresses.items() if isinstance(address, str)}
        except (OSError, ValueError, AttributeError):
            pass
        self.folder_links = {}
        try:
            saved = json.loads(CONFIG.read_text(encoding="utf-8"))
            self.folder_links = {key: value for key, value in saved.items() if key in PROVIDERS and isinstance(value, str)}
        except (OSError, ValueError, AttributeError):
            pass
        window.title(APP)
        window.geometry("860x530")
        window.minsize(660, 440)
        style = ttk.Style(window)
        style.configure("Heading.TLabel", font=("TkDefaultFont", 23, "bold"), foreground="#233743")
        style.configure("Tile.TButton", font=("TkDefaultFont", 12, "bold"), padding=(14, 22))
        outer = ttk.Frame(window, padding=24)
        outer.pack(fill="both", expand=True)
        header = ttk.Frame(outer)
        header.pack(fill="x")
        main = ttk.Frame(header)
        main.pack(side="left", fill="x", expand=True, padx=(0, 16))
        ttk.Label(main, text=APP, style="Heading.TLabel").pack(anchor="w")
        selector = ttk.Frame(main)
        selector.pack(fill="x", pady=(12, 6))
        self.select = ttk.Combobox(selector, state="readonly", textvariable=self.printer)
        self.select.pack(side="left", fill="x", expand=True)
        self.select.bind("<<ComboboxSelected>>", lambda _: self.show_status())
        self.refresh_button = ttk.Button(selector, text="Refresh printers", command=self.refresh)
        self.refresh_button.pack(side="left", padx=(7, 0))
        ttk.Label(main, textvariable=self.status, wraplength=490).pack(anchor="w")
        ttk.Label(main, textvariable=self.ink, wraplength=490).pack(anchor="w", pady=(5, 0))
        button_row(main, [("View print queue", self.view_queue), ("Ink printer address", self.configure_ink)])
        image = Path(__file__).resolve().parent.parent / "printer.png"
        if image.is_file():
            art = ttk.Label(header)
            art.pack(side="right")
            with Image.open(image) as printer_image:
                show_image(art, printer_image, (174, 116))
        ttk.Separator(outer).pack(fill="x", pady=18)
        tiles = ttk.Frame(outer)
        tiles.pack(fill="both", expand=True)
        actions = (("Print Document", self.document), ("Print Photo", self.photo), ("Scan", self.scan),
                   ("Cloud", self.cloud), ("Maintenance", self.maintenance))
        for index, (name, action) in enumerate(actions):
            row, column = divmod(index, 3)
            tiles.grid_columnconfigure(column, weight=1, uniform="dashboard")
            tiles.grid_rowconfigure(row, weight=1)
            ttk.Button(tiles, text=name, command=action, style="Tile.TButton").grid(
                row=row, column=column, sticky="nsew", padx=6, pady=6)
        window.after_idle(self.refresh)
        window.after(20000, self.poll_ink)

    def refresh(self):
        self.refresh_button.configure(state="disabled")
        self.status.set("Looking for printers…")

        def done(queues):
            self.queues = queues
            self.select.configure(values=list(queues))
            if self.printer.get() not in queues:
                self.printer.set(next(iter(queues), ""))
            self.refresh_button.configure(state="normal")
            self.show_status()

        def failed(error):
            self.refresh_button.configure(state="normal")
            self.status.set(str(error))

        run_in_background(self.window, svc.printers, done, failed)

    def show_status(self):
        text = self.queues.get(self.printer.get())
        self.status.set(text or "No printer queue found. Add a printer in Fedora’s printer settings.")

        self.update_ink()

    def view_queue(self):
        printer = self.printer.get()
        if printer:
            QueueWindow(self.window, printer)
        else:
            show_error(self.window, "Print queue", "Select a printer first.")

    def configure_ink(self):
        printer = self.printer.get()
        if not printer:
            show_error(self.window, "Ink levels", "Select a printer first.")
            return
        answer = simpledialog.askstring("Ink printer address",
            "Enter the printer's local IP address, hostname, or IPP URL. Clear it to use automatic detection.",
            parent=self.window, initialvalue=self.ink_addresses.get(printer, ""))
        if answer is None:
            return
        try:
            address = printing.printer_address(answer)
            updated = dict(self.ink_addresses)
            if address:
                updated[printer] = address
            else:
                updated.pop(printer, None)
            self.address_file.parent.mkdir(parents=True, exist_ok=True)
            self.address_file.write_text(json.dumps(updated, indent=2), encoding="utf-8")
            self.ink_addresses = updated
            self.update_ink()
        except (OSError, ValueError) as error:
            show_error(self.window, "Ink printer address", error)

    def poll_ink(self):
        self.update_ink(quiet=True)
        self.window.after(20000, self.poll_ink)

    def update_ink(self, quiet=False):
        printer = self.printer.get()
        address = self.ink_addresses.get(printer, "")
        key = (printer, address)
        if not printer:
            self.ink.set("Ink levels unavailable")
            return
        if key in self.ink_pending:
            return
        if not quiet:
            self.ink.set("Checking ink levels…")
        self.ink_pending.add(key)

        def finish(result):
            self.ink_pending.discard(key)
            current = self.printer.get()
            if key != (current, self.ink_addresses.get(current, "")):
                return
            levels, origin = result
            if not levels:
                self.ink.set("Ink levels unavailable")
                return
            from time import strftime
            reported = " · ".join(f"{name} {value}%" for name, value in levels)
            self.ink.set(f"{reported}   ({origin}, checked {strftime('%H:%M')})")

        run_in_background(self.window, lambda: printing.refresh_ink(printer, address), finish,
                          lambda _: finish(([], "")))

    def document(self, folder=None):
        path = filedialog.askopenfilename(parent=self.window, initialdir=folder, filetypes=[
            ("Documents", "*.pdf *.txt *.ps *.odt *.docx *.rtf"), ("All files", "*")])
        if not path:
            return
        try:
            if Path(path).suffix.lower() in (".pdf", ".txt", ".ps"):
                PrintSettings(self.window, self.printer.get(), path)
            else:
                svc.command("xdg-open", str(Path(path).resolve()), timeout=10)
        except (RuntimeError, OSError) as error:
            show_error(self.window, "Print Document", error)

    def photo(self, folder=None):
        path = filedialog.askopenfilename(parent=self.window, initialdir=folder, filetypes=IMAGE_TYPES)
        if path:
            try:
                PhotoEditor(self.window, self.printer.get(), path)
            except (OSError, ValueError) as error:
                show_error(self.window, "Print Photo", error)

    def scan(self, folder=None):
        ScannerWindow(self.window, folder)

    def maintenance(self):
        queue = self.printer.get()
        path = "/printers/" + quote(queue, safe="") if queue else "/printers/"
        if not webbrowser.open("http://localhost:631" + path):
            show_error(self.window, "Maintenance", "Could not open the local CUPS printer page.")

    def cloud(self):
        dialog = tk.Toplevel(self.window)
        dialog.title("Cloud · " + APP)
        pane = ttk.Frame(dialog, padding=20)
        pane.pack(fill="both", expand=True)
        selected = tk.StringVar(dialog, next(iter(PROVIDERS)))
        provider = dropdown(pane, "Cloud provider", list(PROVIDERS), selected)
        link = tk.StringVar(dialog)
        ttk.Label(pane, textvariable=link, wraplength=430).pack(anchor="w", pady=10)

        def refresh(_=None):
            link.set(self.folder_links.get(selected.get(), "Choose a folder synced by your cloud provider."))

        def choose():
            path = filedialog.askdirectory(parent=dialog)
            if path:
                updated = {**self.folder_links, selected.get(): path}
                try:
                    CONFIG.parent.mkdir(parents=True, exist_ok=True)
                    CONFIG.write_text(json.dumps(updated, indent=2), encoding="utf-8")
                    self.folder_links = updated
                    refresh()
                except OSError as error:
                    show_error(dialog, "Link synced folder", error)

        def use(action):
            path = self.folder_links.get(selected.get())
            if not path or not Path(path).is_dir():
                show_error(dialog, "Cloud", "Link an available synced folder first.")
            else:
                action(path)

        provider.bind("<<ComboboxSelected>>", refresh)
        refresh()
        button_row(pane, [("Open provider website", lambda: webbrowser.open(PROVIDERS[selected.get()])),
                          ("Link synced folder", choose)])
        button_row(pane, [("Print document", lambda: use(self.document)), ("Print photo", lambda: use(self.photo)),
                          ("Scan to folder", lambda: use(self.scan))])


def main():
    if sys.argv[1:] == ["--self-test"]:
        svc.self_test()
        return
    window = tk.Tk()
    Dashboard(window)
    window.mainloop()


if __name__ == "__main__":
    main()
