#include "ios_dialog.h"

#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface FilePickerDelegate : NSObject <UIDocumentPickerDelegate>
@property (nonatomic) SDL_DialogFileCallback callback;
@property (nonatomic) void *userdata;
@end

@implementation FilePickerDelegate

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
	const char **files = SDL_calloc(urls.count + 1, sizeof(*files));
	size_t i = 0;

	(void)controller;

	if (files)
	{
		for (NSURL *url in urls)
			files[i++] = url.fileSystemRepresentation;
	}

	self.callback(self.userdata, files, -1);
	SDL_free(files);
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller
{
	const char *files[] = {NULL};

	(void)controller;
	self.callback(self.userdata, files, -1);
}

@end

static UIViewController *GetRootViewController(SDL_Window *window)
{
	UIWindow *uiwindow;

	if (!window)
		return nil;

	uiwindow = (__bridge UIWindow *)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_UIKIT_WINDOW_POINTER, NULL);
	return uiwindow.rootViewController;
}

void iOS_ShowOpenFileDialog(SDL_DialogFileCallback callback, void *userdata, SDL_Window *window, const char *defaultpath, bool allowmany)
{
	static FilePickerDelegate *delegate; // the picker doesn't keep it alive

	@autoreleasepool
	{
		UIViewController *root = GetRootViewController(window);
		UIDocumentPickerViewController *picker;

		if (!root)
		{
			callback(userdata, NULL, -1);
			return;
		}

		if (root.presentedViewController) // already open
			return;

		if (!delegate)
			delegate = [[FilePickerDelegate alloc] init];
		delegate.callback = callback;
		delegate.userdata = userdata;

		// The system doesn't know the types of addons, so allow any file (but not folders).
		// They're copied to the app's temporary files, as the originals can be out of its reach.
		picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
		picker.delegate = delegate;
		picker.allowsMultipleSelection = allowmany;
		picker.shouldShowFileExtensions = YES;
		if (defaultpath && *defaultpath)
			picker.directoryURL = [NSURL fileURLWithPath:@(defaultpath) isDirectory:YES];

		[root presentViewController:picker animated:YES completion:nil];
	}
}

bool iOS_WindowHasDialog(SDL_Window *window)
{
	@autoreleasepool
	{
		return GetRootViewController(window).presentedViewController != nil;
	}
}

void iOS_DeletePickedFiles(void)
{
	@autoreleasepool
	{
		NSString *bundleid = NSBundle.mainBundle.bundleIdentifier;

		if (!bundleid)
			return;

		// This is where the system puts them.
		[NSFileManager.defaultManager removeItemAtPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[bundleid stringByAppendingString:@"-Inbox"]] error:nil];
	}
}
