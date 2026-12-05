#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

// The public Syphon SDK 5 Metal API used by the preview. OBS ships the
// framework binary and shaders, without its development headers.
// https://github.com/Syphon/Syphon-Framework/blob/main/SyphonMetalServer.h
NS_ASSUME_NONNULL_BEGIN

@interface SyphonMetalServer : NSObject

- (nullable instancetype)initWithName:(nullable NSString *)name
                                device:(id<MTLDevice>)device
                               options:(nullable NSDictionary<NSString *, id> *)options;

- (void)publishFrameTexture:(id<MTLTexture>)texture
            onCommandBuffer:(id<MTLCommandBuffer>)commandBuffer
                imageRegion:(NSRect)region
                    flipped:(BOOL)flipped NS_SWIFT_NAME(publish(_:on:region:flipped:));

@end

NS_ASSUME_NONNULL_END
