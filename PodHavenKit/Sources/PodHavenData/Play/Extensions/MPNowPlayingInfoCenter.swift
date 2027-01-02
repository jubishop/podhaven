// Copyright Justin Bishop, 2025

public import FactoryKit
import Foundation
public import MediaPlayer

extension Container {
  public var mpNowPlayingInfoCenter: Factory<any MPNowPlayingInfoCenterable> {
    Factory(self) { MPNowPlayingInfoCenter.default() }
  }
}

extension MPNowPlayingInfoCenter: MPNowPlayingInfoCenterable {}
