targetScope = 'resourceGroup'

@description('Deployment location')
param location string = resourceGroup().location

@description('Container App name')
param containerAppName string = 'wordpress'

@description('Existing Azure Container Registry name used by the Container App image pull.')
param containerRegistryName string

@description('Resource group name containing the existing Azure Container Registry. Defaults to current resource group when empty.')
param containerRegistryResourceGroupName string

@description('Hostname suffix for the container registry, for example azurecr.io.')
param containerRegistryHostSuffix string = 'azurecr.io'

@description('MySQL administrator username')
param mysqlAdminUser string = 'wpadmin'

@secure()
@description('MySQL administrator password')
param mysqlAdminPassword string

param tags object = {}

var uniqueSuffix = toLower(uniqueString(resourceGroup().id))

var storageAccountName = take('st${uniqueSuffix}', 24)
var shareName = 'wordpress'

var mysqlServerName = 'mysql-${uniqueSuffix}'
var acaEnvName = 'aca-env-${uniqueSuffix}'
var containerAppIdentityName = take('id-${containerAppName}-${uniqueSuffix}', 128)
var useAcrRegistry = !empty(containerRegistryName)
var useAcrInCurrentResourceGroup = useAcrRegistry && empty(containerRegistryResourceGroupName)
var useAcrInDifferentResourceGroup = useAcrRegistry && !empty(containerRegistryResourceGroupName)

//
// Storage Account
//
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'

  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowSharedKeyAccess: true
  }
  tags: union(tags, { securityControl: 'Ignore' })
}

resource fileService 'Microsoft.Storage/storageAccounts/fileServices@2023-05-01' = {
  parent: storage
  name: 'default'
}

resource fileShare 'Microsoft.Storage/storageAccounts/fileServices/shares@2023-05-01' = {
  parent: fileService
  name: shareName


  properties: {
    shareQuota: 20
  }  
}

//
// MySQL Flexible Server
//
resource mysql 'Microsoft.DBforMySQL/flexibleServers@2023-12-30' = {
  name: mysqlServerName
  location: location
  tags: tags

  sku: {
    tier: 'Burstable'
    name: 'Standard_B1ms'
  }

  properties: {
    administratorLogin: mysqlAdminUser
    administratorLoginPassword: mysqlAdminPassword

    version: '8.0.21'

    createMode: 'Default'

    storage: {
      storageSizeGB: 32
    }

    backup: {
      backupRetentionDays: 7
    }

    network: {
      publicNetworkAccess: 'Enabled'
    }
  }
}

resource wordpressDb 'Microsoft.DBforMySQL/flexibleServers/databases@2023-12-30' = {
  parent: mysql
  name: 'wordpress'
}

resource mysqlFirewallRule 'Microsoft.DBforMySQL/flexibleServers/firewallRules@2023-12-30' = {
  parent: mysql
  name: 'AllowAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

//
// ACA Environment
//
resource managedEnv 'Microsoft.App/managedEnvironments@2025-01-01' = {
  name: acaEnvName
  location: location

  properties: {
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
  }
}

resource containerAppIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: containerAppIdentityName
  location: location
  tags: tags
}

module containerAppAcrPullCurrentRg './core/security/registry-access.bicep' = if (useAcrInCurrentResourceGroup) {
  name: '${deployment().name}-acr-pull-current-rg'
  params: {
    containerRegistryName: containerRegistryName
    principalId: containerAppIdentity.properties.principalId
  }
}

module containerAppAcrPullOtherRg './core/security/registry-access.bicep' = if (useAcrInDifferentResourceGroup) {
  name: '${deployment().name}-acr-pull-other-rg'
  scope: resourceGroup(containerRegistryResourceGroupName)
  params: {
    containerRegistryName: containerRegistryName
    principalId: containerAppIdentity.properties.principalId
  }
}

//
// Storage key lookup
//
var storageKey = storage.listKeys().keys[0].value

//
// ACA File Mount Registration
//
resource acaStorage 'Microsoft.App/managedEnvironments/storages@2025-01-01' = {
  parent: managedEnv
  name: 'wordpress-storage'

  properties: {
    azureFile: {
      accountName: storage.name
      accountKey: storageKey
      shareName: shareName
      accessMode: 'ReadWrite'
    }
  }
}

//
// WordPress ACA
//
resource wordpress 'Microsoft.App/containerApps@2025-01-01' = {
  name: containerAppName
  location: location
  tags: tags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${containerAppIdentity.id}': {}
    }
  }

  properties: {
    managedEnvironmentId: managedEnv.id

    configuration: {
      ingress: {
        external: true
        targetPort: 80
        transport: 'auto'
      }

      secrets: [
        {
          name: 'mysql-password'
          value: mysqlAdminPassword
        }
      ]
      registries: useAcrRegistry ? [
        {
          server: '${containerRegistryName}.${containerRegistryHostSuffix}'
          identity: containerAppIdentity.id
        }
      ] : []
    }

    template: {
      containers: [
        {
          name: 'wordpress'
          image: 'docker.io/library/wordpress:latest'

          resources: {
            cpu: any('0.5')
            memory: '1Gi'
          }

          env: [
            {
              name: 'WORDPRESS_DB_HOST'
              value: '${mysql.name}.mysql.database.azure.com'
            }
            {
              name: 'WORDPRESS_DB_NAME'
              value: 'wordpress'
            }
            {
              name: 'WORDPRESS_DB_USER'
              value: mysqlAdminUser
            }
            {
              name: 'WORDPRESS_DB_PASSWORD'
              secretRef: 'mysql-password'
            }
            {
              name: 'WORDPRESS_CONFIG_EXTRA'
              value: 'define(\'MYSQL_CLIENT_FLAGS\', MYSQLI_CLIENT_SSL);'
            }
          ]

          volumeMounts: [
            {
              volumeName: 'wp-content'
              mountPath: '/var/www/html/wp-content'
            }
          ]
        }
      ]

      volumes: [
        {
          name: 'wp-content'
          storageType: 'AzureFile'
          storageName: acaStorage.name
        }
      ]

      scale: {
        minReplicas: 1
        maxReplicas: 3
      }
    }
  }

  dependsOn: useAcrRegistry ? [
    acaStorage
    wordpressDb
    containerAppAcrPullCurrentRg
    containerAppAcrPullOtherRg
  ] : [
    acaStorage
    wordpressDb
  ]
}

output wordpressUrl string = 'https://${wordpress.properties.configuration.ingress.fqdn}'
output mysqlServer string = mysql.name
output storageAccount string = storage.name
