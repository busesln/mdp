// ArucoBridge.h — OpenCV ArUco algılama + poz (solvePnP) için Swift'e açılan Objective-C arayüzü.
// Bu başlık OpenCV İÇERMEZ (Swift köprü başlığından güvenle içe aktarılır).
// Uygulama (ArucoBridge.mm) yalnız CİHAZ derlemesinde derlenir; OpenCV'nin hazır iOS paketinde
// arm64-simülatör dilimi yok. Swift tarafı `#if !targetEnvironment(simulator)` ile korunur.

#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface MDPMarker : NSObject
@property (nonatomic) int markerId;
/// Görüntü köşeleri (piksel, tampon yönelimi): sol-üst, sağ-üst, sağ-alt, sol-alt.
@property (nonatomic) CGPoint c0, c1, c2, c3;
/// Poz var mı (marker boyutu bilinmiyorsa NO).
@property (nonatomic) BOOL hasPose;
/// OpenCV rvec/tvec — marker -> kamera, cm.
@property (nonatomic) double rx, ry, rz, tx, ty, tz;
/// Yeniden izdüşüm hatası (piksel) — kalite göstergesi.
@property (nonatomic) double reprojError;
@end

@interface MDPArucoDetector : NSObject
/// markerSizesCm: ID -> kenar uzunluğu (cm). Listede olmayan ID'ler için poz hesaplanmaz.
- (instancetype)initWithMarkerSizes:(NSDictionary<NSNumber *, NSNumber *> *)markerSizesCm
    NS_SWIFT_NAME(init(markerSizes:));

/// 8-bit luma düzlemi (YUV 420 bi-planar'ın 0. düzlemi) üzerinde algılama.
- (NSArray<MDPMarker *> *)detectInPixelBuffer:(CVPixelBufferRef)pixelBuffer
                                           fx:(double)fx fy:(double)fy
                                           cx:(double)cx cy:(double)cy
    NS_SWIFT_NAME(detect(in:fx:fy:cx:cy:));
@end

NS_ASSUME_NONNULL_END
