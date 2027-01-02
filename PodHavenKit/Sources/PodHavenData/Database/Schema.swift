// Copyright Justin Bishop, 2025

public import GRDB
import Logging
import PodHavenKit

public enum Schema {
  static let log = Log.as(LogSubsystem.Database.schema)

  // MARK: - Columns

  static let id = Column("id")
  static let creationDate = Column("creationDate")

  // MARK: - Migrator

  // The last migration that also rewrites settings or files, which launch reads right after
  // opening the database, so a library that lacks it migrates through it before launch goes on.
  public static let lastSettingsMigration = "v74"

  // Each migration body is a static func on Schema defined in its own file.
  // Registration order here is authoritative; never reorder or edit a shipped
  // migration, only append the next one. Migrations after `lastSettingsMigration` run
  // while launch goes on, so they may change only the database.
  public static func makeMigrator() -> DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("v1", migrate: migrateV1)
    migrator.registerMigration("v18", migrate: migrateV18)
    migrator.registerMigration("v19", migrate: migrateV19)
    migrator.registerMigration("v20", migrate: migrateV20)
    migrator.registerMigration("v21", migrate: migrateV21)
    migrator.registerMigration("v22", migrate: migrateV22)
    migrator.registerMigration("v23", migrate: migrateV23)
    migrator.registerMigration("v24", migrate: migrateV24)
    migrator.registerMigration("v25", migrate: migrateV25)
    migrator.registerMigration("v26", migrate: migrateV26)
    migrator.registerMigration("v27", migrate: migrateV27)
    migrator.registerMigration("v28", migrate: migrateV28)
    migrator.registerMigration("v29", migrate: migrateV29)
    migrator.registerMigration("v30", migrate: migrateV30)
    migrator.registerMigration("v31", migrate: migrateV31)
    migrator.registerMigration("v32", migrate: migrateV32)
    migrator.registerMigration("v33", migrate: migrateV33)
    migrator.registerMigration("v34", migrate: migrateV34)
    migrator.registerMigration("v35", migrate: migrateV35)
    migrator.registerMigration("v36", migrate: migrateV36)
    migrator.registerMigration("v37", migrate: migrateV37)
    migrator.registerMigration("v38", migrate: migrateV38)
    migrator.registerMigration("v39", migrate: migrateV39)
    migrator.registerMigration("v40", migrate: migrateV40)
    migrator.registerMigration("v41", migrate: migrateV41)
    migrator.registerMigration("v42", migrate: migrateV42)
    migrator.registerMigration("v43", migrate: migrateV43)
    migrator.registerMigration("v44", migrate: migrateV44)
    migrator.registerMigration("v45", migrate: migrateV45)
    migrator.registerMigration("v46", migrate: migrateV46)
    migrator.registerMigration("v47", migrate: migrateV47)
    migrator.registerMigration("v48", migrate: migrateV48)
    migrator.registerMigration("v49", migrate: migrateV49)
    migrator.registerMigration("v50", migrate: migrateV50)
    migrator.registerMigration("v51", migrate: migrateV51)
    migrator.registerMigration("v52", migrate: migrateV52)
    migrator.registerMigration("v53", migrate: migrateV53)
    migrator.registerMigration("v54", migrate: migrateV54)
    migrator.registerMigration("v55", migrate: migrateV55)
    migrator.registerMigration("v56", migrate: migrateV56)
    migrator.registerMigration("v57", migrate: migrateV57)
    migrator.registerMigration("v58", migrate: migrateV58)
    migrator.registerMigration("v59", migrate: migrateV59)
    migrator.registerMigration("v60", migrate: migrateV60)
    migrator.registerMigration("v61", migrate: migrateV61)
    migrator.registerMigration("v62", migrate: migrateV62)
    migrator.registerMigration("v63", migrate: migrateV63)
    migrator.registerMigration("v64", migrate: migrateV64)
    migrator.registerMigration("v65", migrate: migrateV65)
    migrator.registerMigration("v66", migrate: migrateV66)
    migrator.registerMigration("v67", migrate: migrateV67)
    migrator.registerMigration("v68", migrate: migrateV68)
    migrator.registerMigration("v69", migrate: migrateV69)
    migrator.registerMigration("v70", migrate: migrateV70)
    migrator.registerMigration("v71", migrate: migrateV71)
    migrator.registerMigration("v72", migrate: migrateV72)
    migrator.registerMigration("v73", migrate: migrateV73)
    migrator.registerMigration("v74", migrate: migrateV74)
    migrator.registerMigration("v75", migrate: migrateV75)
    migrator.registerMigration("v76", migrate: migrateV76)
    migrator.registerMigration("v77", migrate: migrateV77)
    migrator.registerMigration("v78", migrate: migrateV78)
    migrator.registerMigration("v79", migrate: migrateV79)
    migrator.registerMigration("v80", migrate: migrateV80)
    migrator.registerMigration("v81", migrate: migrateV81)
    migrator.registerMigration("v82", migrate: migrateV82)
    migrator.registerMigration("v83", migrate: migrateV83)
    migrator.registerMigration("v84", migrate: migrateV84)
    migrator.registerMigration("v85", migrate: migrateV85)
    migrator.registerMigration("v86", migrate: migrateV86)
    migrator.registerMigration("v87", migrate: migrateV87)
    migrator.registerMigration("v88", migrate: migrateV88)
    migrator.registerMigration("v89", migrate: migrateV89)
    migrator.registerMigration("v90", migrate: migrateV90)
    migrator.registerMigration("v91", migrate: migrateV91)
    // GRDB's default foreign key check scans every table while launch waits to read the library.
    // Only a migration that can break existing references, such as a table rebuild, needs it.
    migrator.registerMigration("v92", foreignKeyChecks: .immediate, migrate: migrateV92)
    return migrator
  }
}
