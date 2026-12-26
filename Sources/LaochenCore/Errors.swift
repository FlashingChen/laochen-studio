import Foundation

/// Stable, machine-readable error codes. Agents may switch on these.
public enum ErrorCode: String, Codable, Sendable, CaseIterable {
    // Project and package
    case noProject = "no_project"
    case projectExists = "project_exists"
    case projectNotFound = "project_not_found"
    case invalidProject = "invalid_project"
    case unsupportedSchema = "unsupported_schema"
    case videoRequired = "video_required"
    case videoUnreadable = "video_unreadable"
    case ioError = "io_error"
    // Recording
    case permissionDenied = "permission_denied"
    case alreadyRecording = "already_recording"
    case notRecording = "not_recording"
    case recordingActive = "recording_active"
    case targetNotFound = "target_not_found"
    case captureFailed = "capture_failed"
    case noCursorData = "no_cursor_data"
    // Action runner approval and control
    case userDenied = "user_denied"
    case approvalTimeout = "approval_timeout"
    case actionCancelled = "action_cancelled"
    case windowNotFrontmost = "window_not_frontmost"
    // Rendering and export
    case renderFailed = "render_failed"
    case exportFailed = "export_failed"
    case exportNotFound = "export_not_found"
    case exportCancelled = "export_cancelled"
    // Times and ranges
    case invalidTime = "invalid_time"
    case invalidRange = "invalid_range"
    case outOfRange = "out_of_range"
    case timeCut = "time_cut"
    case nothingToDelete = "nothing_to_delete"
    case emptyTimeline = "empty_timeline"
    // Entities
    case clipNotFound = "clip_not_found"
    case zoomNotFound = "zoom_not_found"
    case tiltNotFound = "tilt_not_found"
    case cameraNotFound = "camera_not_found"
    case maskNotFound = "mask_not_found"
    case assetNotFound = "asset_not_found"
    case overrideNotFound = "override_not_found"
    case duplicateId = "duplicate_id"
    case zoomOverlap = "zoom_overlap"
    case tiltOverlap = "tilt_overlap"
    case cameraOverlap = "camera_overlap"
    case overrideOverlap = "override_overlap"
    // Values
    case invalidValue = "invalid_value"
    case invalidOp = "invalid_op"
    case missingArgument = "missing_argument"
    case notSupported = "not_supported"
    case imageNotFound = "image_not_found"
    // History and checkpoints
    case nothingToUndo = "nothing_to_undo"
    case nothingToRedo = "nothing_to_redo"
    case checkpointNotFound = "checkpoint_not_found"
    case checkpointExists = "checkpoint_exists"
    case invalidCheckpointName = "invalid_checkpoint_name"
    // Transport and misc
    case notImplemented = "not_implemented"
    case unknownMethod = "unknown_method"
    case invalidRequest = "invalid_request"
    case internalError = "internal_error"
}

/// The single error type surfaced by LaochenCore. Always has a stable `code`.
public struct LaochenError: Error, Codable, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    public let code: ErrorCode
    public let message: String
    public let hint: String?

    public init(_ code: ErrorCode, _ message: String, hint: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
    }

    /// Returns a copy whose message is prefixed, used to say which batch op failed.
    public func prefixed(_ prefix: String) -> LaochenError {
        LaochenError(code, "\(prefix): \(message)", hint: hint)
    }

    public var description: String { "\(code.rawValue): \(message)" }
    public var errorDescription: String? { message }
}
