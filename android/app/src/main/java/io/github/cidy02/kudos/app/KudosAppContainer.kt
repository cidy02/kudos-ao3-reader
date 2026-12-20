package io.github.cidy02.kudos.app

import android.content.Context
import androidx.room.Room
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.account.AO3AccountListCountsCache
import io.github.cidy02.kudos.account.AccountListRepository
import io.github.cidy02.kudos.auth.AndroidAO3CookieStore
import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.auth.AO3PostingPseudStore
import io.github.cidy02.kudos.auth.EncryptedFileAO3SessionStore
import io.github.cidy02.kudos.auth.LiveAO3SessionValidator
import io.github.cidy02.kudos.backup.BackupRepository
import io.github.cidy02.kudos.backup.SyncRepository
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.KudosDatabaseMigrations
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.data.preferences.kudosSettingsDataStore
import io.github.cidy02.kudos.files.CustomFontRepository
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.LibraryRepository
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.network.ao3.OkHttpAO3Client
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseRepository
import io.github.cidy02.kudos.network.ao3.browse.FandomCatalogCache
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentRepository
import io.github.cidy02.kudos.network.ao3.comments.CommentCache
import io.github.cidy02.kudos.network.ao3.comments.CommentDraftStore
import io.github.cidy02.kudos.network.ao3.comments.commentDraftDataStore
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxRepository
import io.github.cidy02.kudos.network.ao3.series.AO3SeriesRepository
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import io.github.cidy02.kudos.network.ao3.writes.DefaultAO3AuthenticatedClient
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRepository
import io.github.cidy02.kudos.network.ao3.preferences.AO3PreferencesRepository
import io.github.cidy02.kudos.network.ao3.search.AO3SearchRepository
import io.github.cidy02.kudos.network.ao3.search.AO3TagAutocompleteRepository
import io.github.cidy02.kudos.network.github.GitHubReleaseClient
import io.github.cidy02.kudos.reader.ReaderRepository
import io.github.cidy02.kudos.reader.ReadingLogService
import io.github.cidy02.kudos.search.SavedSearchRepository
import io.github.cidy02.kudos.update.AppUpdateInstaller
import io.github.cidy02.kudos.update.AppUpdateNotifier
import io.github.cidy02.kudos.update.AppUpdatePreferences
import io.github.cidy02.kudos.update.AppUpdateRepository
import io.github.cidy02.kudos.update.AppVersion
import io.github.cidy02.kudos.works.DownloadQueue
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.works.WorkRepository

class KudosAppContainer(
    context: Context,
    appScope: CoroutineScope? = null
) {
    private val appContext = context.applicationContext

    val database: KudosDatabase by lazy {
        Room.databaseBuilder(
            appContext,
            KudosDatabase::class.java,
            KudosDatabase.DatabaseName
        )
            .addMigrations(
                KudosDatabaseMigrations.MIGRATION_1_2,
                KudosDatabaseMigrations.MIGRATION_2_3,
                KudosDatabaseMigrations.MIGRATION_3_4,
                KudosDatabaseMigrations.MIGRATION_4_5,
                KudosDatabaseMigrations.MIGRATION_5_6,
                KudosDatabaseMigrations.MIGRATION_6_7,
                KudosDatabaseMigrations.MIGRATION_7_8,
                KudosDatabaseMigrations.MIGRATION_8_9,
                KudosDatabaseMigrations.MIGRATION_9_10,
                KudosDatabaseMigrations.MIGRATION_10_11,
                KudosDatabaseMigrations.MIGRATION_11_12,
                KudosDatabaseMigrations.MIGRATION_12_13,
                KudosDatabaseMigrations.MIGRATION_13_14,
                KudosDatabaseMigrations.MIGRATION_14_15,
                KudosDatabaseMigrations.MIGRATION_15_16,
                KudosDatabaseMigrations.MIGRATION_16_17,
                KudosDatabaseMigrations.MIGRATION_17_18,
                KudosDatabaseMigrations.MIGRATION_18_19
            )
            .build()
    }

    val workFileStore: WorkFileStore by lazy {
        WorkFileStore(appContext.filesDir.toPath(), persistenceGate)
    }

    val localDataFootprintScanner by lazy {
        io.github.cidy02.kudos.settings.LocalDataFootprintScanner(
            database, workRepository, appContext.filesDir.toPath(), appContext.cacheDir.toPath()
        )
    }

    val fontFileStore: FontFileStore by lazy {
        FontFileStore(appContext.filesDir.toPath())
    }

    val settingsRepository: SettingsRepository by lazy {
        SettingsRepository(appContext.kudosSettingsDataStore)
    }

    /** One shared instance app-wide — see PrivacyGate's doc comment for why. */
    val privacyGate: PrivacyGate by lazy {
        PrivacyGate().also { gate ->
            // iOS PrivacyGate.noteSignedInAccount: another account starts with nothing revealed.
            appScope?.launch { authorRepository.sessionChanges.drop(1).collect { gate.clearReveals() } }
        }
    }

    val customFontRepository: CustomFontRepository by lazy {
        CustomFontRepository(
            customFontDao = database.customFontDao(),
            fontFileStore = fontFileStore,
            settingsRepository = settingsRepository,
            cacheDirectory = appContext.cacheDir
        )
    }

    val ao3Client: OkHttpAO3Client by lazy {
        OkHttpAO3Client()
    }

    val authRepository: AO3AuthRepository by lazy {
        AO3AuthRepository(
            sessionStore = EncryptedFileAO3SessionStore(appContext),
            cookieStore = AndroidAO3CookieStore(),
            sessionValidator = LiveAO3SessionValidator(client = ao3Client),
            commentDraftStore = commentDraftStore
        )
    }
    val collectionDetailRepository: io.github.cidy02.kudos.account.AO3CollectionDetailRepository by lazy {
        io.github.cidy02.kudos.account.AO3CollectionDetailRepository(
            ao3Client = ao3Client,
            authRepository = authRepository
        )
    }

    val writingDraftsRepository: io.github.cidy02.kudos.account.WritingDraftsRepository by lazy {
        io.github.cidy02.kudos.account.WritingDraftsRepository(
            authenticatedClient,
            authRepository,
            countsCache = accountListCountsCache
        )
    }

    val accountListRepository: AccountListRepository by lazy {
        AccountListRepository(
            client = ao3Client,
            authRepository = authRepository,
            settingsRepository = settingsRepository,
            countsCache = accountListCountsCache
        )
    }

    val authenticatedClient: AO3AuthenticatedClient by lazy {
        DefaultAO3AuthenticatedClient(
            getClient = ao3Client,
            postClient = ao3Client,
            authRepository = authRepository
        )
    }

    val writeRepository: AO3WriteRepository by lazy {
        AO3WriteRepository(authenticatedClient)
    }

    val authorRepository: AO3AuthorRepository by lazy {
        AO3AuthorRepository(
            publicClient = ao3Client,
            authenticatedClient = authenticatedClient
        )
    }

    /** Favorites › Authors: each author's newest work, asked for only while that list is open. */
    val authorNewestWorkStore: io.github.cidy02.kudos.library.AuthorNewestWorkStore by lazy {
        io.github.cidy02.kudos.library.AuthorNewestWorkStore(
            sessionScope = { "${authenticatedClient.username().orEmpty()}|${authenticatedClient.sessionGeneration()}" },
            sessionChanges = authorRepository.sessionChanges
        ) { username ->
            authorRepository.loadWorks(
                io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute(username),
                sort = io.github.cidy02.kudos.network.ao3.author.AO3AuthorWorksSort(
                    io.github.cidy02.kudos.network.ao3.author.AO3AuthorWorksSortColumn.DatePosted)
            )
        }
    }

    val preferencesRepository: AO3PreferencesRepository by lazy {
        AO3PreferencesRepository(client = authenticatedClient)
    }

    val postingPseudStore: AO3PostingPseudStore by lazy {
        AO3PostingPseudStore(appContext)
    }

    val accountListCountsCache: AO3AccountListCountsCache by lazy {
        AO3AccountListCountsCache()
    }

    val writingTabStateStore: WritingTabStateStore by lazy {
        SharedPreferencesWritingTabStateStore(
            appContext.getSharedPreferences("ao3_writing_tab_state", Context.MODE_PRIVATE)
        )
    }

    val writingTextRecovery: io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery by lazy {
        io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery.inFilesDir(
            appContext.filesDir.toPath()
        ) { username ->
            WritingTabEvents.notifyDraftSaved(username)
        }
    }

    /**
     * Local manuscripts (WRITE-1): one store for `filesDir/Writing/`, laid out as iOS's
     * Application Support `Writing/`. Never sent to AO3, not in `.kudosbackup` or Folder Sync.
     */
    val writingDocumentStore: io.github.cidy02.kudos.writing.store.WritingDocumentStore by lazy {
        io.github.cidy02.kudos.writing.store.WritingDocumentStore(
            io.github.cidy02.kudos.writing.store.WritingDocumentStore.defaultRoot(appContext.filesDir.toPath())
        )
    }

    val writingTabController: WritingTabController by lazy {
        WritingTabController(
            writingStateStore = writingTabStateStore,
            recoveryStore = writingTextRecovery,
            countsCache = accountListCountsCache,
            cachedHeaderForUser = { username ->
                authorRepository.cachedDashboard(
                    io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute(username)
                )
            },
            localDocumentsRoot = io.github.cidy02.kudos.writing.store.WritingDocumentStore.defaultRoot(
                appContext.filesDir.toPath()
            )
        )
    }

    /** Words written per day in the editor (WRITE-7, iOS `StudioWritingDayLog`): `filesDir/Writing/day-log.json`. */
    val writingDayLog: io.github.cidy02.kudos.writing.studio.StudioWritingDayLog by lazy {
        io.github.cidy02.kudos.writing.studio.StudioWritingDayLog(
            io.github.cidy02.kudos.writing.studio.StudioWritingDayLog.defaultPath(appContext.filesDir.toPath())
        )
    }

    val commentRepository: AO3CommentRepository by lazy {
        AO3CommentRepository(
            publicClient = ao3Client,
            authenticatedClient = authenticatedClient,
            pseudStore = postingPseudStore,
            cache = CommentCache(appContext!!)
        )
    }

    val commentDraftStore: CommentDraftStore by lazy {
        CommentDraftStore(appContext.commentDraftDataStore)
    }

    val inboxRepository: AO3InboxRepository by lazy {
        AO3InboxRepository(authenticatedClient, sessionScope = appScope)
    }

    val tagAutocompleteRepository: io.github.cidy02.kudos.network.ao3.search.AO3TagAutocompleteRepository by lazy {
        io.github.cidy02.kudos.network.ao3.search.AO3TagAutocompleteRepository(ao3Client)
    }

    val searchRepository: AO3SearchRepository by lazy {
        AO3SearchRepository(ao3Client, authenticatedClient)
    }

    val workRepository: WorkRepository by lazy {
        WorkRepository(database, workFileStore, tagsRepository)
    }

    val metadataRepository: AO3WorkMetadataRepository by lazy {
        AO3WorkMetadataRepository(ao3Client, authRepository = authRepository)
    }

    /** Fills in subscription cards, which AO3's own listing leaves bare. */
    val sparseWorkEnricher: io.github.cidy02.kudos.network.ao3.work.AO3SparseWorkEnricher by lazy {
        io.github.cidy02.kudos.network.ao3.work.AO3SparseWorkEnricher(
            metadataRepository,
            kotlinx.coroutines.CoroutineScope(
                kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.IO
            )
        )
    }

    val tagsRepository: io.github.cidy02.kudos.network.ao3.work.WorkTagsRepository by lazy {
        io.github.cidy02.kudos.network.ao3.work.WorkTagsRepository(ao3Client, authRepository = authRepository)
    }

    val epubDownloader: AO3EpubDownloader by lazy {
        AO3EpubDownloader(ao3Client)
    }

    val workImporter: WorkImporter by lazy {
        // PDF import reads PdfBox's glyph list and font metrics from the app's assets.
        io.github.cidy02.kudos.works.converters.PdfTextExtractor.installResources(appContext)
        WorkImporter(
            workRepository = workRepository,
            metadataRepository = metadataRepository,
            downloader = epubDownloader,
            fileStore = workFileStore,
            cacheDir = appContext.cacheDir,
            originalPreservationMessage = {
                appContext.getString(io.github.cidy02.kudos.R.string.original_import_preservation_failed)
            }
        )
    }

    val seriesRepository: AO3SeriesRepository by lazy {
        AO3SeriesRepository(client = ao3Client, authenticatedClient = authenticatedClient)
    }

    val downloadQueue: DownloadQueue by lazy {
        DownloadQueue(
            workImporter = workImporter,
            workRepository = workRepository,
            seriesRepository = seriesRepository
        )
    }

    val libraryRepository: LibraryRepository by lazy {
        LibraryRepository(workRepository, settingsRepository.settings, appScope)
    }

    val readingQueueRepository: ReadingQueueRepository by lazy {
        ReadingQueueRepository(
            database,
            epubOnDisk = { workFileStore.workEpubExists(it) },
            enqueueDownloads = { items -> downloadQueue.enqueue(items) }
        )
    }

    val readerRepository: ReaderRepository by lazy {
        ReaderRepository(
            workRepository = workRepository,
            fileStore = workFileStore,
            settingsProvider = { settingsRepository.snapshot() },
            customFontRepository = customFontRepository
        )
    }

    val readingLogService: ReadingLogService by lazy {
        val prefs = appContext.getSharedPreferences("reading-log", Context.MODE_PRIVATE)
        ReadingLogService(
            dao = database.readingLogDao(),
            deviceIdProvider = { ReadingLogService.deviceId(prefs) }
        )
    }

    val annotationRepository: io.github.cidy02.kudos.reader.AnnotationRepository by lazy {
        io.github.cidy02.kudos.reader.AnnotationRepository(
            dao = database.annotationDao(),
            tombstoneDao = database.syncTombstoneDao()
        )
    }

    val fandomCatalogCache: FandomCatalogCache by lazy {
        FandomCatalogCache(appContext.cacheDir.toPath())
    }

    val chapterIndexRepository:
        io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterIndexRepository by lazy {
        io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterIndexRepository(ao3Client, authenticatedClient)
    }

    val persistenceGate: io.github.cidy02.kudos.backup.PersistenceGate by lazy {
        io.github.cidy02.kudos.backup.PersistenceGate()
    }

    val browseRepository: AO3BrowseRepository by lazy {
        AO3BrowseRepository(client = ao3Client, authenticatedClient = authenticatedClient, cache = fandomCatalogCache)
    }

    val backupRepository: BackupRepository by lazy {
        BackupRepository(
            database = database,
            workFileStore = workFileStore,
            fontFileStore = fontFileStore,
            settingsRepository = settingsRepository,
            persistenceGate = persistenceGate,
            cacheDirectory = appContext.cacheDir
        )
    }

    val syncRepository: SyncRepository by lazy {
        SyncRepository(
            context = appContext!!,
            settingsRepository = settingsRepository,
            backupRepository = backupRepository,
            workFileStore = workFileStore,
            fontFileStore = fontFileStore,
            persistenceGate = persistenceGate
        )
    }

    val databaseChangeTracker: io.github.cidy02.kudos.backup.DatabaseChangeTracker by lazy {
        io.github.cidy02.kudos.backup.DatabaseChangeTracker(
            database = database,
            settingsRepository = settingsRepository,
            appScope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.IO)
        )
    }

    val savedSearchRepository: SavedSearchRepository by lazy {
        SavedSearchRepository(
            database.savedSearchDao(),
            tombstoneDao = database.syncTombstoneDao()
        )
    }

    val gitHubReleaseClient: GitHubReleaseClient by lazy {
        GitHubReleaseClient(appVersionForUserAgent = BuildConfig.VERSION_NAME)
    }

    val appUpdateInstaller: AppUpdateInstaller by lazy {
        AppUpdateInstaller(appContext)
    }

    val appUpdateNotifier: AppUpdateNotifier by lazy {
        AppUpdateNotifier(appContext)
    }

    val appUpdatePreferences: AppUpdatePreferences by lazy {
        AppUpdatePreferences(appContext.kudosSettingsDataStore)
    }

    val appUpdateRepository: AppUpdateRepository by lazy {
        AppUpdateRepository(
            releaseClient = gitHubReleaseClient,
            installer = appUpdateInstaller,
            notifier = appUpdateNotifier,
            preferences = appUpdatePreferences,
            currentVersion = AppVersion.parse(BuildConfig.VERSION_NAME)
                ?: error("BuildConfig.VERSION_NAME (${BuildConfig.VERSION_NAME}) is not a valid X.Y.Z version.")
        )
    }
}
