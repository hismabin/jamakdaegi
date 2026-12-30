import llama
import UIKit

/// 폰 안에서 돌리는 번역 AI(Gemma 4 E2B). 무료이고 인터넷도 사용량 제한도 없다.
actor LocalWriter {
    struct Failure: Error {}

    private let path: String
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var onGPU = false
    private var marked = false
    private var kept: [llama_token] = []    // 이미 읽어 둔 앞부분. 매번 같은 지시문을 다시 읽지 않는다.
    private static let room: Int32 = 4096

    init(path: String) { self.path = path }

    func unload() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        (context, model, kept) = (nil, nil, [])
    }

    /// prompt에 이어질 글을 쓴다. 다른 앱을 보는 동안에는 iOS가 그래픽 칩을 막으므로 CPU로 바꿔 돌린다.
    func answer(_ prompt: String, limit: Int, seconds: Double = 40) async throws -> String {
        #if targetEnvironment(simulator)
        let gpu = false
        #else
        let gpu = await MainActor.run { UIApplication.shared.applicationState == .active }
        #endif
        if context == nil || onGPU && !gpu { try load(gpu: gpu) }
        do { return try run(prompt, limit: limit, until: Date() + seconds) } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard onGPU else { kept = []; throw error }
            try load(gpu: false) // 읽는 도중에 앱이 뒤로 간 경우
            return try run(prompt, limit: limit, until: Date() + seconds)
        }
    }

    /// 읽어 들이다가 메모리가 모자라 앱이 꺼지면 이 표시가 남는다. 다음에는 켜지 않고 알려 준다.
    static var died: Bool {
        get { UserDefaults.standard.bool(forKey: "gemmaDied") }
        set { UserDefaults.standard.set(newValue, forKey: "gemmaDied") }
    }

    private func load(gpu: Bool) throws {
        unload()
        Self.died = true
        marked = true
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
        var m = llama_model_default_params()
        m.n_gpu_layers = gpu ? 99 : 0
        m.use_extra_bufts = false // 켜면 2.8GB를 한 벌 더 만들어 메모리가 모자란다
        model = llama_model_load_from_file(path, m)
        guard let model else { clearMark(); throw Failure() }
        var c = llama_context_default_params()
        c.n_ctx = UInt32(Self.room)
        c.n_batch = 512
        c.n_ubatch = 512
        c.n_threads = 4
        c.n_threads_batch = 4
        c.offload_kqv = gpu
        c.op_offload = gpu
        c.swa_full = true
        context = llama_init_from_model(model, c)
        guard context != nil else { unload(); clearMark(); throw Failure() }
        onGPU = gpu
    }

    private func clearMark() { if marked { marked = false; Self.died = false } }

    private func run(_ prompt: String, limit: Int, until: Date) throws -> String {
        guard let model, let context else { throw Failure() }
        let vocab = llama_model_get_vocab(model)
        var tokens = [llama_token](repeating: 0, count: prompt.utf8.count + 8)
        let n = llama_tokenize(vocab, prompt, Int32(prompt.utf8.count), &tokens, Int32(tokens.count), true, true)
        guard n > 0, Int(n) + limit < Int(Self.room) else { throw Failure() }
        tokens.removeLast(tokens.count - Int(n))

        var same = zip(tokens, kept).prefix { $0 == $1 }.count
        same = min(same, tokens.count - 1)
        if !llama_memory_seq_rm(llama_get_memory(context), 0, Int32(same), -1) {
            llama_memory_clear(llama_get_memory(context), true)
            same = 0
        }
        kept = Array(tokens[..<same])
        func read(_ part: [llama_token]) throws {
            var part = part
            let r = part.withUnsafeMutableBufferPointer { llama_decode(context, llama_batch_get_one($0.baseAddress, Int32($0.count))) }
            guard r == 0 else { throw Failure() }
            kept += part
        }
        for i in stride(from: same, to: tokens.count, by: 512) {
            if Task.isCancelled { throw CancellationError() }
            try read(Array(tokens[i..<min(i + 512, tokens.count)]))
        }

        let picker = llama_sampler_chain_init(llama_sampler_chain_default_params())
        defer { llama_sampler_free(picker) }
        llama_sampler_chain_add(picker, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(picker, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(picker, llama_sampler_init_temp(0.3))
        llama_sampler_chain_add(picker, llama_sampler_init_dist(7))
        var bytes: [UInt8] = []
        for _ in 0..<limit {
            if Task.isCancelled { throw CancellationError() }
            if Date() > until { throw Failure() }
            let t = llama_sampler_sample(picker, context, -1)
            if llama_vocab_is_eog(vocab, t) { break }
            var piece = [CChar](repeating: 0, count: 256)
            let k = llama_token_to_piece(vocab, t, &piece, 256, 0, false)
            if k > 0 { bytes += piece[..<Int(k)].map { UInt8(bitPattern: $0) } }
            try read([t])
        }
        clearMark()
        return String(decoding: bytes, as: UTF8.self)
    }
}
