import UIKit
import UserNotifications
import Security
import CoreImage
import Vision
import PhotosUI
import AVFoundation
import WingBellKit
#if canImport(FirebaseMessaging)
import FirebaseCore
import FirebaseMessaging
#endif

@main
final class App: UIResponder, UIApplicationDelegate, AppleHost, PHPickerViewControllerDelegate {
    var window: UIWindow?
    private var inbox: AppleInbox!
    private var selected: MediaSelection?
    private var avatar = false
    private var pushRegistration: String?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        self.window = window
        inbox = AppleInbox(host: self)
        window.rootViewController = inbox.controller()
        window.makeKeyAndVisible()
        #if canImport(FirebaseMessaging)
        if let config = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
           let settings = FirebaseOptions(contentsOfFile: config) {
            FirebaseApp.configure(options: settings)
            Messaging.messaging().delegate = self
        }
        #endif
        return true
    }
    func systemLanguage() -> String { Locale.preferredLanguages.first ?? "en" }

    func requestNotifications() {
        #if canImport(FirebaseMessaging)
        guard FirebaseApp.app() != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            if granted { DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() } }
        }
        #endif
    }

    func applicationDidBecomeActive(_ application: UIApplication) { inbox.resume() }
    func applicationDidEnterBackground(_ application: UIApplication) { inbox.pause() }
    func appVersion() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let revision = Bundle.main.object(forInfoDictionaryKey: "WingBellRevision") as? String ?? ""
        return revision.isEmpty ? version : "\(version)-\(revision)"
    }
    func pushToken() -> String? { pushRegistration }

    private var key: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"flutter_secure_storage_service",
         kSecAttrAccount as String:"session"]
    }
    func readAccount() -> String? {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { return "" }
        return String(data:data, encoding:.utf8) ?? ""
    }
    func writeAccount(value: String) -> Bool {
        let attributes: [String:Any] = [kSecValueData as String:Data(value.utf8),
            kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(key as CFDictionary,attributes as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(key.merging(attributes) { _,v in v } as CFDictionary,nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
    private func cache(_ id: String) throws -> URL {
        let dir = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        return dir.appendingPathComponent(id + ".json")
    }
    func readCache(id: String) -> String? {
        do {
            let file = try cache(id)
            if !FileManager.default.fileExists(atPath:file.path) { return nil }
            return try String(contentsOf:file,encoding:.utf8)
        } catch { return "" }
    }
    func historyPath(id: String) -> String? {
        do {
            var dir = try cache(id).deletingLastPathComponent().appendingPathComponent("History", isDirectory:true)
            try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true,
                attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
            return dir.appendingPathComponent(id + ".sqlite").path
        } catch { return nil }
    }
    func removeCache(id: String) {
        try? FileManager.default.removeItem(at:cache(id))
    }
    func getSetting(key: String) -> String? { UserDefaults.standard.string(forKey:key) }
    func setSetting(key: String,value: String) { UserDefaults.standard.set(value,forKey:key) }
    func openLink(url: String) -> Bool {
        guard let target=URL(string:url),["https","http"].contains(target.scheme?.lowercased() ?? "") else { return false }
        UIApplication.shared.open(target)
        return true
    }
    func showSettings() -> Bool {
        guard let target = URL(string:UIApplication.openSettingsURLString) else { return false }
        UIApplication.shared.open(target)
        return true
    }
    func qrCode(text: String) -> String? {
        let filter=CIFilter(name:"CIQRCodeGenerator")
        filter?.setValue(Data(text.utf8), forKey:"inputMessage")
        guard let ci=filter?.outputImage?.transformed(by:CGAffineTransform(scaleX:10,y:10)),
              let cg=CIContext().createCGImage(ci,from:ci.extent) else {return nil}
        return UIImage(cgImage:cg).pngData()?.base64EncodedString()
    }

    func choose(mode: String, result: MediaSelection) {
        selected=result
        avatar=mode=="avatar"
        if mode=="camera" {
            let view = Scanner()
            view.modalPresentationStyle = .fullScreen
            view.finish = { [weak self] code in self?.complete(code) }
            view.album = { [weak self] in self?.album() }
            window?.rootViewController?.present(view, animated:true)
        } else { album() }
    }
    private func complete(_ value: String?) {
        let callback = selected
        selected = nil
        callback?.finish(value: value)
    }
    private func album() {
        var config=PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit=1
        let view=PHPickerViewController(configuration:config)
        view.delegate=self
        window?.rootViewController?.present(view,animated:true)
    }
    func picker(_ picker: PHPickerViewController,didFinishPicking results:[PHPickerResult]) {
        picker.dismiss(animated:true)
        guard let provider=results.first?.itemProvider else {complete(nil);return}
        let isAvatar=avatar
        provider.loadObject(ofClass:UIImage.self) { [weak self] object,_ in
            var answer: String? = ""
            if let image=object as? UIImage {
                if isAvatar {
                    let scale=128/min(image.size.width,image.size.height)
                    let w=image.size.width*scale, h=image.size.height*scale
                    let format=UIGraphicsImageRendererFormat()
                    format.scale=1
                    let icon=UIGraphicsImageRenderer(size:CGSize(width:128,height:128),format:format).image { _ in
                        image.draw(in:CGRect(x:(128-w)/2,y:(128-h)/2,width:w,height:h))
                    }
                    answer=icon.pngData()?.base64EncodedString()
                } else if let cg=image.cgImage {
                    let request=VNDetectBarcodesRequest()
                    request.symbologies=[.qr]
                    try? VNImageRequestHandler(cgImage:cg,options:[:]).perform([request])
                    // An unreadable picture must reach the form as an error, not as a cancellation.
                    let codes=(request.results ?? []).compactMap { $0.payloadStringValue }
                    answer=codes.first { AppleKt.validInvite(text:$0) } ?? codes.first ?? ""
                }
            }
            DispatchQueue.main.async { self?.complete(answer) }
        }
    }
}
#if canImport(FirebaseMessaging)
extension App: MessagingDelegate {
    func messaging(_ messaging: Messaging, didReceiveRegistrationToken token: String?) {
        pushRegistration=token
        inbox.resume()
    }
}
#endif

final class Scanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var finish: ((String?)->Void)?
    var album: (()->Void)?
    let session=AVCaptureSession()
    var preview: AVCaptureVideoPreviewLayer?
    var complete=false
    private let hint=UILabel()
    private let settings=UIButton(type:.system)
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let close=UIButton(type:.close)
        close.addAction(UIAction { [weak self] _ in self?.returnCode(nil) },for:.touchUpInside)
        let gallery=UIButton(type:.system)
        gallery.setImage(UIImage(systemName:"photo.circle.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:40)),for:.normal)
        gallery.tintColor = .white
        gallery.addAction(UIAction { [weak self] _ in
            self?.complete=true
            self?.dismiss(animated:true,completion:self?.album)
        },for:.touchUpInside)
        let frame=UIView()
        frame.layer.borderWidth=2
        frame.layer.cornerRadius=20
        frame.layer.borderColor=UIColor.white.cgColor
        hint.textColor = .white
        hint.textAlignment = .center
        hint.numberOfLines=0
        settings.setTitle(UiText.shared.openSettings,for:.normal)
        settings.tintColor = .white
        settings.isHidden=true
        settings.addAction(UIAction { _ in
            if let target=URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(target) }
        },for:.touchUpInside)
        for child in [frame,close,gallery,hint,settings] { child.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(child) }
        let safe=view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.leftAnchor.constraint(equalTo:safe.leftAnchor,constant:20),close.topAnchor.constraint(equalTo:safe.topAnchor,constant:16),
            gallery.rightAnchor.constraint(equalTo:safe.rightAnchor,constant:-28),gallery.bottomAnchor.constraint(equalTo:safe.bottomAnchor,constant:-22),
            frame.centerXAnchor.constraint(equalTo:view.centerXAnchor),frame.centerYAnchor.constraint(equalTo:view.centerYAnchor),
            frame.widthAnchor.constraint(equalToConstant:264),frame.heightAnchor.constraint(equalToConstant:264),
            hint.topAnchor.constraint(equalTo:frame.bottomAnchor,constant:20),hint.centerXAnchor.constraint(equalTo:view.centerXAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualTo:view.widthAnchor,constant:-48),
            settings.topAnchor.constraint(equalTo:hint.bottomAnchor,constant:8),settings.centerXAnchor.constraint(equalTo:view.centerXAnchor)])
        AVCaptureDevice.requestAccess(for:.video) { granted in
            DispatchQueue.main.async {
                if !granted {
                    self.hint.text=UiText.shared.cameraHint
                    self.settings.isHidden=false
                } else if !self.complete { self.start() }
            }
        }
    }
    private func start() {
        guard let device=AVCaptureDevice.default(for:.video),let input=try? AVCaptureDeviceInput(device:device),session.canAddInput(input) else {return}
        session.addInput(input)
        let output=AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {return}
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self,queue:.main)
        output.metadataObjectTypes=[.qr]
        let layer=AVCaptureVideoPreviewLayer(session:session)
        layer.videoGravity = .resizeAspectFill
        layer.frame=view.bounds
        view.layer.insertSublayer(layer,at:0)
        preview=layer
        DispatchQueue.global(qos:.userInitiated).async { self.session.startRunning() }
    }
    override func viewDidLayoutSubviews(){super.viewDidLayoutSubviews();preview?.frame=view.bounds}
    override func viewDidDisappear(_ animated:Bool){super.viewDidDisappear(animated);session.stopRunning()}
    func returnCode(_ code:String?) {
        guard !complete else{return}
        complete=true
        dismiss(animated:true) { self.finish?(code) }
    }
    func metadataOutput(_ output:AVCaptureMetadataOutput,didOutput values:[AVMetadataObject],from connection:AVCaptureConnection) {
        let codes=values.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        if let code=codes.first(where:{ AppleKt.validInvite(text:$0) }) { returnCode(code) }
        else if !codes.isEmpty { hint.text=UiText.shared.badInvite }
    }
}
