// Kullanım: swift scripts/make_menu_icon.swift <çıktı.pdf>
// Finder sağ tık menüsü için tek renkli simge üretir: uygulama simgesindeki üst üste üç kitap ve onları saran
// kayış, 16x16 pt ızgarada dolu şekiller olarak (ince çizgi koyu temada seçilmesi zor kalıyordu). Siyah çizilir; eklenti menü açılırken temaya göre açık ya da koyu
// renge boyar (Finder şablon işaretini korumuyor). Vektör (PDF) olduğu için her ölçekte keskindir.
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "MenuIcon.pdf"
var box = CGRect(x: 0, y: 0, width: 16, height: 16)
guard let ctx = CGContext(URL(fileURLWithPath: out) as CFURL, mediaBox: &box, nil) else {
    fatalError("PDF oluşturulamadı: \(out)")
}
ctx.beginPDFPage(nil)
ctx.setFillColor(NSColor.black.cgColor)
ctx.setStrokeColor(NSColor.black.cgColor)

// Kayış ve çevresindeki boşluk; kitaplar bu boşluğun dışına çizilir ki kayışa yapışmasın.
// (PDF'te "silme" karışım kipi yok; bu yüzden kırpma yolu kullanılır.)
let strap = CGRect(x: 8.9, y: 0.6, width: 1.6, height: 14.8)
ctx.saveGState()
ctx.addRect(box)
ctx.addRect(strap.insetBy(dx: -0.75, dy: -1))
ctx.clip(using: .evenOdd)

// Üç kitap (alttan üste); ortadaki uygulama simgesindeki gibi biraz daha kısa.
let books: [CGRect] = [
    CGRect(x: 1.5, y: 1.4, width: 13.0, height: 3.6),
    CGRect(x: 2.5, y: 6.2, width: 11.0, height: 3.6),
    CGRect(x: 2.0, y: 11.0, width: 12.0, height: 3.6),
]
for b in books {
    ctx.addPath(CGPath(roundedRect: b, cornerWidth: 1.0, cornerHeight: 1.0, transform: nil))
    ctx.fillPath()
}

ctx.restoreGState()

// Kayış
ctx.addPath(CGPath(roundedRect: strap, cornerWidth: 0.6, cornerHeight: 0.6, transform: nil))
ctx.fillPath()

ctx.endPDFPage()
ctx.closePDF()
