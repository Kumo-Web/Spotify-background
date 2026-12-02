param location string = 'uksouth'
param cosmosAccountName string = 'cosmo-spotify'
param developerPrincipalId string

resource cosmos 'Microsoft.DocumentDB/databaseAccounts@2026-03-15' = {
  name: cosmosAccountName
  location: location

  kind: 'GlobalDocumentDB'

  properties: {
    databaseAccountOfferType: 'Standard'
    enableFreeTier: true
    capacity: {
      totalThroughputLimit: 1000
    }
    locations: [
      {
        locationName: location
        failoverPriority: 0 // 0 = the primary (and only) region
        isZoneRedundant: false // zone redundancy costs extra
      }
    ]
    enableMultipleWriteLocations: false
    enableAutomaticFailover: true
    minimalTlsVersion: 'Tls12'
    disableLocalAuth: true
    consistencyPolicy: {
      defaultConsistencyLevel: 'Session'
    }
    backupPolicy: {
      type: 'Periodic'
      periodicModeProperties: {
        backupIntervalInMinutes: 240 // a backup every 4 hours
        backupRetentionIntervalInHours: 8 // keep the last 8 hours (two backups, the free amount)
        backupStorageRedundancy: 'Local' // copies stay in UK South
      }
    }
  }
}
resource database 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases@2026-03-15' = {
  parent: cosmos
  name: 'spotify' // must equal Cosmos:DatabaseName in appsettings

  properties: {
    resource: {
      id: 'spotify'
    }
    options: {
      throughput: 1000
    }
  }
}

resource container 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2026-03-15' = {
  parent: database
  name: 'app' // must equal Cosmos:ContainerName in appsettings

  properties: {
    resource: {
      id: 'app' // must be the same as `name`
      partitionKey: {
        paths: [
          '/spotifyUserId'
        ]
        kind: 'Hash'
      }

      // -1 means "TTL is switched on, but nothing expires unless the document says so".
      // OAuthState documents set their own ttl (a few minutes), so abandoned logins clean
      // themselves up. Leave this out and Cosmos ignores the per-document ttl entirely.
      defaultTtl: -1
    }
  }
}

resource apiIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-spotify-api'
  location: location
}

// Printed after each deploy. The clientId goes to the API as AZURE_CLIENT_ID in stage 5;
// the id (full resource ID) is how stage 5 attaches the identity to the Container App.
output apiIdentityClientId string = apiIdentity.properties.clientId
output apiIdentityId string = apiIdentity.id

resource dataContributor 'Microsoft.DocumentDB/databaseAccounts/sqlRoleDefinitions@2026-03-15' existing = {
  parent: cosmos
  name: '00000000-0000-0000-0000-000000000002' // Cosmos DB Built-in Data Contributor
}

// Cosmos's OWN role assignment (data plane), not an Azure RBAC one.
resource apiCosmosAccess 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2026-03-15' = {
  parent: cosmos
  name: guid(cosmos.id, apiIdentity.id, dataContributor.id)
  properties: {
    roleDefinitionId: dataContributor.id // which role
    principalId: apiIdentity.properties.principalId // who gets it
    scope: cosmos.id // where: the whole account
  }
}

resource developerCosmosAccess 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2026-03-15' = {
  parent: cosmos
  name: guid(cosmos.id, developerPrincipalId, dataContributor.id)
  properties: {
    roleDefinitionId: dataContributor.id
    principalId: developerPrincipalId
    scope: cosmos.id
  }
}

// ------------------------------------------------------------------------------------------------------------------------
//  Container Registry
// ------------------------------------------------------------------------------------------------------------------------

var suffix = uniqueString(resourceGroup().id)

var acrPullRoleId = '7f951dda-4ed3-4680-a7ca-43fe172d538d' //Acr role ID global to Azure

resource registry 'Microsoft.ContainerRegistry/registries@2026-09-01-preview' = {
  name: 'acrspotify${suffix}'
  location: location
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: false //we are pulling with Identity instead of usign passwords
    roleAssignmentMode: 'LegacyRegistryPermissions'
  }
}

resource webIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2025-05-31-preview' = {
  name: 'id-spotify-web'
  location: location
}

resource apiAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: registry
  name: guid(registry.id, apiIdentity.id, acrPullRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPullRoleId)
    principalId: apiIdentity.properties.principalId
    principalType: 'ServicePrincipal' //to avoid "principal not found" error right after an identity is created
  }
}

resource webAcrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: registry
  name: guid(registry.id, webIdentity.id, acrPullRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPullRoleId)
    principalId: webIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

output registryName string = registry.name
output registryLoginServer string = registry.properties.loginServer

// ------------------------------------------------------------------------------------------------------------------------
//  Logs adn app running
// ------------------------------------------------------------------------------------------------------------------------

resource logs 'Microsoft.OperationalInsights/workspaces@2026-03-01' = {
  name: 'log-spotify'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    workspaceCapping: {
      dailyQuotaGb: json('0.15')
    }
  }
}

resource containerEnv 'Microsoft.App/managedEnvironments@2026-07-01' = {
  name: 'cae-spotify'
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logs.properties.customerId
        sharedKey: logs.listKeys().primarySharedKey
      }
    }
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
  }
}
