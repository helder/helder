package helder.web.image;

// The system's image decoders where helder uses them (Image.decode reads
// the rest): iOS's ImageIO, Android's AImageDecoder, the target's picked
// when compiled; none elsewhere.
#if (hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64")
typedef SystemDecoder = helder.platform.apple.ImageDecoder;
#elseif (hxmc.target == "android-arm64" || hxmc.target == "android-x86_64")
typedef SystemDecoder = helder.platform.android.ImageDecoder;
#end
