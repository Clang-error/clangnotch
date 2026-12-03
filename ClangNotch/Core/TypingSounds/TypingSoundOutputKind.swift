import CoreAudio

enum TypingSoundOutputKind {
    case headphones
    case speakers
    /// USB and whatever else doesn't tell which it is: the user says, device by device.
    case unknown

    /// `jack`: a built-in output whose sound goes to the headphone jack.
    init(transport: UInt32, jack: Bool) {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            self = .headphones
        case kAudioDeviceTransportTypeBuiltIn:
            self = jack ? .headphones : .speakers
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            self = .speakers
        default:
            self = .unknown
        }
    }

    /// `allowed`: the user let this device in, which counts for an unknown one only.
    func plays(headphonesOnly: Bool, allowed: Bool) -> Bool {
        !headphonesOnly || self == .headphones || (self == .unknown && allowed)
    }
}
