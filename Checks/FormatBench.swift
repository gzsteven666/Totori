import Foundation

@MainActor
func benchmarkAvailableFormats() {
    let model = AppModel()
    let files = (0..<1000).map { i in
        let ext = ["jpg", "PNG", "heic"][i % 3]
        let url = URL(fileURLWithPath: "/tmp/file-\(i).\(ext)", isDirectory: false)
        return InputFile(url: url, kind: .image, size: 0)
    }
    model.files = files
    let expected = model.availableFormats
    var samples = [Double]()
    for _ in 0..<11 {
        model.files = files
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<11 {
            precondition(model.availableFormats == expected)
        }
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }
    print("AppModel.availableFormats (first + 10 reads)", samples.sorted()[5], "ms", expected.map(\.ext))
}
