platform :ios, '27.0'

project 'TokenAI.xcodeproj'

target 'IOSLocalLLM' do
  # Native ONNX inference for the official KittenTTS 0.8 artifacts.
  # Pinned so a catalog download can never change the runtime ABI beneath it.
  # Supports local SHA-256-verified podspecs in build/local-pods/ when
  # download.onnxruntime.ai's CDN is unreachable.
  local_c_spec = File.expand_path('build/local-pods/onnxruntime-c.podspec.json', __dir__)
  local_objc_spec = File.expand_path('build/local-pods/onnxruntime-objc.podspec.json', __dir__)
  if File.exist?(local_c_spec) && File.exist?(local_objc_spec)
    pod 'onnxruntime-c', :podspec => 'build/local-pods/onnxruntime-c.podspec.json'
    pod 'onnxruntime-objc', :podspec => 'build/local-pods/onnxruntime-objc.podspec.json'
  else
    pod 'onnxruntime-objc', '1.30.0'
  end

  target 'IOSLocalLLMTests' do
    inherit! :search_paths
  end
end
