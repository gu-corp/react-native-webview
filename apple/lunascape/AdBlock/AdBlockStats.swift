//
//  AdBlockStats.swift
//

import Foundation

@available(iOS 13.0.0, *)
public actor AdBlockStats {
    public static let shared = AdBlockStats()
    private(set) var availableFilterLists: [CachedAdBlockEngine.Source: CachedAdBlockEngine.FilterListInfo]
    private(set) var resourcesInfo: CachedAdBlockEngine.ResourcesInfo?
    private(set) var cachedEngines: [CachedAdBlockEngine.Source: CachedAdBlockEngine]
    private var currentCompileTask: Task<(), Never>?
    
    @MainActor var enabledSources: [CachedAdBlockEngine.Source] {
        var enabledSources: [CachedAdBlockEngine.Source] = [.adBlock, .filterList(componentId: "cdbbhgbmjhfnhnmgeddbliobbofkgdhe"), .filterList(componentId: "bfpgedeaaibpoidldhjcknekahbikncb"), .filterList(componentId: "llgjaaddopeckcifdceaaadmemagkepi")]
      return enabledSources
    }
    
    init() {
      cachedEngines = [:]
      availableFilterLists = [:]
    }
    
    func makeEngineScriptTypes(frameURL: URL, isMainFrame: Bool) async -> Set<UserScriptType> {
      // Add any engine scripts for this frame
      return await cachedEngines().enumerated().asyncMap({ index, cachedEngine -> Set<UserScriptType> in
        do {
          return try await cachedEngine.makeEngineScriptTypes(
            frameURL: frameURL, isMainFrame: isMainFrame, index: index
          )
        } catch {
          assertionFailure()
          return []
        }
      }).reduce(Set<UserScriptType>(), { partialResult, scriptTypes in
        return partialResult.union(scriptTypes)
      })
    }
    
    func shouldBlock(requestURL: URL, sourceURL: URL, resourceType: AdblockRustEngine.ResourceType) async -> Bool {
      // No engine is ready yet (the lists still compile at launch): let the request go at once. The
      // WKContentRuleList blocks ads at the network level meanwhile.
      guard !cachedEngines.isEmpty else { return false }
      let sources = await self.enabledSources
      return await cachedEngines(for: sources).asyncConcurrentMap({ cachedEngine in
        return await cachedEngine.shouldBlock(
          requestURL: requestURL,
          sourceURL: sourceURL,
          resourceType: resourceType
        )
      }).contains(where: { $0 })
    }
    
    public func compile(
      lazyInfo: CachedAdBlockEngine.FilterListInfo, resourcesInfo: CachedAdBlockEngine.ResourcesInfo
    ) async {
      await currentCompileTask?.value
      
      currentCompileTask = Task {
        // Compile engine
        if cachedEngines[lazyInfo.source] == nil {
          // Compile away from this actor. A Task made here runs on the actor, so compiling in it kept
          // shouldBlock and cachedEngines() waiting until every list was compiled: at launch, a restored
          // tab's requests (a YouTube video's data among them) were held for that long and the video
          // did not play (lunascape-mobile#5651). They are now answered with the engines that are ready.
          let engine = await Task.detached(priority: .utility) { () -> CachedAdBlockEngine? in
            do {
              return try CachedAdBlockEngine.compile(filterListInfo: lazyInfo, resourcesInfo: resourcesInfo)
            } catch {
              print("Failed to compile engine for \(lazyInfo.source.debugDescription)")
              return nil
            }
          }.value
          if let engine {
            add(engine: engine)
          }
        }
      }
      
      await currentCompileTask?.value
    }
    
    @MainActor func cachedEngines() async -> [CachedAdBlockEngine] {
        return await self.cachedEngines(for: self.enabledSources)
    }
    
    private func add(engine: CachedAdBlockEngine) {
        cachedEngines[engine.filterListInfo.source] = engine
        availableFilterLists[engine.filterListInfo.source] = engine.filterListInfo
        self.resourcesInfo = engine.resourcesInfo
    }
    
    private func cachedEngines(for sources: [CachedAdBlockEngine.Source]) -> [CachedAdBlockEngine] {
      return sources.compactMap { source -> CachedAdBlockEngine? in
        return cachedEngines[source]
      }
    }
}

@available(iOS 13.0.0, *)
extension CachedAdBlockEngine.FilterListInfo {
  var blocklistType: ContentBlockerManager.BlocklistType? {
    switch source {
    case .adBlock:
      // Normally this should be .generic(.blockAds)
      // but this content blocker is coming from slim-list
      return nil
    case .filterList(let componentId):
      return .filterList(componentId: componentId, isAlwaysAggressive: true)
    case .filterListURL(let uuid):
      return .customFilterList(uuid: uuid)
    }
  }
}
