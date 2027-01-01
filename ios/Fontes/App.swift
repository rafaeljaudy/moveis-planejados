import SwiftUI
import RoomPlan
import WebKit
import simd

@main
struct MoveisApp: App {
    var body: some Scene { WindowGroup { Tela() } }
}

/// Liga o editor (página local) ao escaneamento e ao compartilhamento do iPhone.
@MainActor
final class Ponte: NSObject, ObservableObject, WKScriptMessageHandler {
    @Published var escaneando = false
    @Published var aviso: String?
    weak var web: WKWebView?

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        if m.name == "escanear" {
            if RoomCaptureSession.isSupported { escaneando = true } else { aviso = "Este aparelho não tem LiDAR." }
        } else if m.name == "salvar", let d = m.body as? [String: String],
                  let nome = d["nome"], let dados = d["dados"].flatMap({ Data(base64Encoded: $0) }) {
            compartilhar(nome: nome, dados: dados)
        }
    }

    func receber(_ sala: CapturedRoom) {
        escaneando = false
        do {
            let dados = try JSONSerialization.data(withJSONObject: Self.exportar(sala))
            // Cópia no app Arquivos, para abrir também no computador.
            let pasta = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try dados.write(to: pasta.appendingPathComponent("escaneamento.json"))
            try? sala.export(to: pasta.appendingPathComponent("escaneamento.usdz"))
            let texto = String(decoding: dados, as: UTF8.self)
            web?.evaluateJavaScript("receberEscaneamento(\(texto))") { [weak self] r, e in
                if e != nil || (r as? Bool) != true { self?.aviso = "Não encontrei paredes. Escaneie de novo, devagar e com a luz acesa." }
            }
        } catch { aviso = "Não consegui guardar o escaneamento: \(error.localizedDescription)" }
    }

    /// Formato cru, em metros. A conta de paredes, janelas e aparelhos fica no editor.
    static func exportar(_ s: CapturedRoom) -> [String: Any] {
        func item(_ d: simd_float3, _ t: simd_float4x4, _ tipo: String) -> [String: Any] {
            let dim: [Double] = [Double(d.x), Double(d.y), Double(d.z)]
            var m: [Double] = []
            for c in [t.columns.0, t.columns.1, t.columns.2, t.columns.3] {
                m.append(Double(c.x)); m.append(Double(c.y)); m.append(Double(c.z)); m.append(Double(c.w))
            }
            return ["tipo": tipo, "d": dim, "t": m]
        }
        var paredes: [[String: Any]] = []
        for w in s.walls { paredes.append(item(w.dimensions, w.transform, "parede")) }
        var vaos: [[String: Any]] = []
        for w in s.windows { vaos.append(item(w.dimensions, w.transform, "janela")) }
        for w in s.doors { vaos.append(item(w.dimensions, w.transform, "porta")) }
        for w in s.openings { vaos.append(item(w.dimensions, w.transform, "abertura")) }
        var objetos: [[String: Any]] = []
        for o in s.objects { objetos.append(item(o.dimensions, o.transform, String(describing: o.category))) }
        return ["versao": 1, "paredes": paredes, "vaos": vaos, "objetos": objetos]
    }

    private func compartilhar(nome: String, dados: Data) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent((nome as NSString).lastPathComponent)
        do { try dados.write(to: url) } catch { aviso = "Não consegui gerar o arquivo."; return }
        guard let raiz = web?.window?.rootViewController else { return }
        let folha = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        folha.popoverPresentationController?.sourceView = web
        raiz.present(folha, animated: true)
    }
}

struct Tela: View {
    @StateObject private var ponte = Ponte()
    var body: some View {
        Editor(ponte: ponte)
            .background(Color(red: 0.067, green: 0.071, blue: 0.078).ignoresSafeArea())
            .preferredColorScheme(.dark)
            .fullScreenCover(isPresented: $ponte.escaneando) { Escaner(ponte: ponte).ignoresSafeArea() }
            .alert("Atenção", isPresented: Binding(get: { ponte.aviso != nil }, set: { if !$0 { ponte.aviso = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(ponte.aviso ?? "") }
    }
}

struct Editor: UIViewRepresentable {
    let ponte: Ponte
    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.userContentController.add(ponte, name: "escanear")
        c.userContentController.add(ponte, name: "salvar")
        let w = WKWebView(frame: .zero, configuration: c)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.isScrollEnabled = false
        ponte.web = w
        if let u = Bundle.main.url(forResource: "editor", withExtension: "html") {
            w.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent())
        }
        return w
    }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

struct Escaner: UIViewControllerRepresentable {
    let ponte: Ponte
    func makeUIViewController(context: Context) -> EscanerVC { let v = EscanerVC(); v.ponte = ponte; return v }
    func updateUIViewController(_ v: EscanerVC, context: Context) {}
}

final class EscanerVC: UIViewController, RoomCaptureViewDelegate {
    weak var ponte: Ponte?
    private var captura: RoomCaptureView!
    private let pronto = UIButton(configuration: .filled())
    private var sala: CapturedRoom?
    private var parou = false

    override func viewDidLoad() {
        super.viewDidLoad()
        captura = RoomCaptureView(frame: view.bounds)
        captura.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        captura.delegate = self
        view.addSubview(captura)

        let sair = UIButton(configuration: .gray())
        sair.setTitle("Cancelar", for: .normal)
        sair.addAction(UIAction { [weak self] _ in self?.captura.captureSession.stop(); self?.ponte?.escaneando = false }, for: .touchUpInside)
        pronto.setTitle("Terminei", for: .normal)
        pronto.tintColor = UIColor(red: 1, green: 0.48, blue: 0.35, alpha: 1)
        pronto.addAction(UIAction { [weak self] _ in self?.avancar() }, for: .touchUpInside)
        for b in [sair, pronto] { b.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(b) }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            sair.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16), sair.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            sair.heightAnchor.constraint(equalToConstant: 44),
            pronto.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16), pronto.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            pronto.heightAnchor.constraint(equalToConstant: 44)])
    }
    override func viewDidAppear(_ a: Bool) {
        super.viewDidAppear(a)
        UIApplication.shared.isIdleTimerDisabled = true
        if !parou { captura.captureSession.run(configuration: RoomCaptureSession.Configuration()) }
    }
    override func viewWillDisappear(_ a: Bool) {
        super.viewWillDisappear(a)
        UIApplication.shared.isIdleTimerDisabled = false
        if !parou { captura.captureSession.stop() }
    }
    private func avancar() {
        if let sala { ponte?.receber(sala); return }
        parou = true
        pronto.isEnabled = false
        pronto.setTitle("Processando…", for: .normal)
        captura.captureSession.stop()
    }
    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool { true }
    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        if let error { ponte?.escaneando = false; ponte?.aviso = "O escaneamento falhou: \(error.localizedDescription)"; return }
        sala = processedResult
        pronto.isEnabled = true
        pronto.setTitle("Montar móveis", for: .normal)
    }
}
