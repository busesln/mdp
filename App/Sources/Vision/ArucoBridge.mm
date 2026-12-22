// ArucoBridge.mm — yalnız cihaz derlemesi (bkz. project.yml EXCLUDED_SOURCE_FILE_NAMES[sdk=iphonesimulator*]).
// OpenCV başlıkları Apple başlıklarından ÖNCE gelmeli (NO/YES makro çakışması).
#ifdef __cplusplus
#import <opencv2/core.hpp>
#import <opencv2/imgproc.hpp>
#import <opencv2/calib3d.hpp>
#import <opencv2/objdetect/aruco_detector.hpp>
#endif

#import "ArucoBridge.h"

@implementation MDPMarker
@end

@implementation MDPArucoDetector {
    cv::aruco::ArucoDetector _detector;
    NSDictionary<NSNumber *, NSNumber *> *_sizes;
}

- (instancetype)initWithMarkerSizes:(NSDictionary<NSNumber *, NSNumber *> *)markerSizesCm {
    if ((self = [super init])) {
        _sizes = [markerSizesCm copy];
        cv::aruco::Dictionary dict = cv::aruco::getPredefinedDictionary(cv::aruco::DICT_4X4_50);
        cv::aruco::DetectorParameters params;
        params.cornerRefinementMethod = cv::aruco::CORNER_REFINE_SUBPIX;   // ≤5 cm hedefi için alt-piksel köşe
        _detector = cv::aruco::ArucoDetector(dict, params);
    }
    return self;
}

- (NSArray<MDPMarker *> *)detectInPixelBuffer:(CVPixelBufferRef)pb
                                           fx:(double)fx fy:(double)fy
                                           cx:(double)cx cy:(double)cy {
    NSMutableArray<MDPMarker *> *out = [NSMutableArray array];
    if (CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return out;

    std::vector<int> ids;
    std::vector<std::vector<cv::Point2f>> corners;
    @try {
        const bool planar = CVPixelBufferIsPlanar(pb);
        void *base = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb);
        const int w = (int)(planar ? CVPixelBufferGetWidthOfPlane(pb, 0) : CVPixelBufferGetWidth(pb));
        const int h = (int)(planar ? CVPixelBufferGetHeightOfPlane(pb, 0) : CVPixelBufferGetHeight(pb));
        const size_t stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb);
        cv::Mat gray(h, w, CV_8UC1, base, stride);   // kopyasız luma görünümü
        _detector.detectMarkers(gray, corners, ids);
    } @finally {
        CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    }

    cv::Matx33d K(fx, 0, cx, 0, fy, cy, 0, 0, 1);
    cv::Mat dist = cv::Mat::zeros(1, 5, CV_64F);   // iPhone ISP geometrik bozulmayı zaten düzeltiyor

    for (size_t i = 0; i < ids.size(); i++) {
        MDPMarker *m = [MDPMarker new];
        m.markerId = ids[i];
        const auto &c = corners[i];
        m.c0 = CGPointMake(c[0].x, c[0].y);
        m.c1 = CGPointMake(c[1].x, c[1].y);
        m.c2 = CGPointMake(c[2].x, c[2].y);
        m.c3 = CGPointMake(c[3].x, c[3].y);

        NSNumber *size = _sizes[@(ids[i])];
        if (size != nil) {
            const double s = size.doubleValue / 2.0;
            // IPPE_SQUARE nesne noktaları sırası (OpenCV belgesi): sol-üst, sağ-üst, sağ-alt, sol-alt.
            std::vector<cv::Point3d> obj = { {-s, s, 0}, {s, s, 0}, {s, -s, 0}, {-s, -s, 0} };
            std::vector<cv::Point2d> img(c.begin(), c.end());
            cv::Vec3d rvec, tvec;
            if (cv::solvePnP(obj, img, K, dist, rvec, tvec, false, cv::SOLVEPNP_IPPE_SQUARE)) {
                m.hasPose = YES;
                m.rx = rvec[0]; m.ry = rvec[1]; m.rz = rvec[2];
                m.tx = tvec[0]; m.ty = tvec[1]; m.tz = tvec[2];
                std::vector<cv::Point2d> proj;
                cv::projectPoints(obj, rvec, tvec, K, dist, proj);
                double err = 0;
                for (int k = 0; k < 4; k++) err += cv::norm(proj[k] - img[k]);
                m.reprojError = err / 4.0;
            }
        }
        [out addObject:m];
    }
    return out;
}

@end
