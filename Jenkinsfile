// Required Jenkins plugins:
//   - Pipeline Utility Steps  (provides readJSON used to load the build config)
//   - Zulip                    (provides zulipNotification used in the post block)
//   - Mailer                   (provides the Mailer post-build step)
//   - Azure Credentials        (provides azureServicePrincipal for code signing)

import groovy.transform.Field
import org.jenkinsci.plugins.workflow.steps.FlowInterruptedException

@Field def build_type = 'Release'
@Field def archs_to_build = []
@Field def archs_to_pack = []
@Field def archs = []
@Field def train = null

def do_init(list) {
    withCredentials([string(credentialsId: 'kicad-sentry-dsn', variable: 'KICAD_SENTRY_DSN')]) {
      pwsh '.\\build.ps1 -Config -VcpkgPath C:\\vcpkg -SentryDsn $Env:KICAD_SENTRY_DSN'
    }
    pwsh ".\\build.ps1 -Init"
    list.each { item ->
      echo "Doing init for ${item}"
      try {
        pwsh ".\\build.ps1 -Vcpkg -Latest -Arch ${item}"
        archs_to_build.add( item )
      } catch (FlowInterruptedException e) {
        throw e
      } catch (err) {
        currentBuild.result='UNSTABLE'
        echo 'Exception occurred: ' + err.toString()
        echo "Failed vcpkg for ${item}"
      }
    }

    if( archs_to_build.size() == 0 )
    {
      currentBuild.result='FAILURE'
    }
}

def do_build(arches) {
    pwsh "Get-ChildItem .out -Exclude '*-pdb' | Remove-Item -Recurse -ErrorAction SilentlyContinue"
    
    arches.each { arch ->
      echo "Doing build for ${arch} ${build_type}"
      try {
        $latestFlag = (train == 'nightly') ? ' -Latest' : ''
        pwsh ".\\build.ps1 -Build -Arch ${arch} -BuildConfigName ${params.BUILD_CONFIG}" + $latestFlag
        archs_to_pack.add( arch )
      } catch (FlowInterruptedException e) {
        throw e
      } catch (err) {
        currentBuild.result='UNSTABLE'
        echo 'Exception occurred: ' + err.toString()
        echo "Failed build for ${arch} ${build_type}"
      }
    }
    
    if( archs_to_pack.size() == 0 )
    {
      currentBuild.result='FAILURE'
    }
}

def do_package(arches, lite) {
    arches.each { arch ->
      echo "Doing package for ${arch} ${build_type}"

      withCredentials([azureServicePrincipal('kicad-azuresigntool')]) {
        try {
          $signString = ' -Sign -SignAKV $True -AKVUrl "https://kicad-codesign.vault.azure.net/" -AKVTenantId $Env:AZURE_TENANT_ID -AKVAppId $Env:AZURE_CLIENT_ID -AKVAppSecret $Env:AZURE_CLIENT_SECRET -AKVCertName "' + params.AKV_KEY_NAME + '"'

          if( lite ) {
              echo "Building lite package"
              $cmd = ".\\build.ps1 -Package -Arch ${arch} -BuildConfigName ${params.BUILD_CONFIG} -Lite -Prepare \$True" + $signString
          } else {
              echo "Packaging full release"
              $cmd = ".\\build.ps1 -Package -Arch ${arch} -BuildConfigName ${params.BUILD_CONFIG} -DebugSymbols -SentryArtifact \$True -Prepare \$True" + $signString
          }
          
          pwsh  $cmd
        } catch (FlowInterruptedException e) {
          throw e
        } catch (err) {
          currentBuild.result='UNSTABLE'
          echo 'Exception occurred: ' + err.toString()
          echo "Failed package for ${arch} ${build_type}"
        }
      }

    }
}

pipeline {
    agent { label 'msvc' }
    options {
      timestamps ()
      skipDefaultCheckout true
      timeout(time: 12, unit: 'HOURS')
    }
    environment {
        LC_ALL = 'C'
        VCPKG_BINARY_SOURCES='nuget,kicad,readwrite'
    }
    parameters {
        booleanParam(name: 'LITE_PKG_ONLY', defaultValue: false, description: 'Skip building the full installer')
        booleanParam(name: 'CLEAN_WS', defaultValue: false, description: 'Clean workspace')
        text(name: 'BUILD_CONFIG', defaultValue: 'kicad-nightly', description: '')
        booleanParam(name: 'BUILD_ARM64', defaultValue: true, description: 'Build arm64')
        booleanParam(name: 'BUILD_X64', defaultValue: true, description: 'Build 64-bit')
        booleanParam(name: 'BUILD_X86', defaultValue: false, description: 'Build 32-bit')
        text(name: 'AKV_KEY_NAME', defaultValue: 'KiCad2025SigningKey', description: 'Name of code sign cert in Azure Key Vault')
    }


    stages {
      stage ('Checkout') {
          steps {
              script {
                if (params.CLEAN_WS == true) {
                  cleanWs()
                }
              }
              checkout([$class: 'GitSCM', branches: [[name: '*/master']],
              doGenerateSubmoduleConfigurations: false,
              extensions: [],
              submoduleCfg: [],
              userRemoteConfigs: [[credentialsId: '',
              url: 'https://gitlab.com/kicad/packaging/kicad-win-builder.git']]])

              script {
                def cfg = readJSON file: "build-configs/${params.BUILD_CONFIG}.json"
                train = cfg.train
                echo "Train: ${train} (from ${params.BUILD_CONFIG}.json)"

                zulipSend stream: 'jenkins',
                          message: ":hourglass: **${params.BUILD_CONFIG}** — Build [#${env.BUILD_NUMBER}](${env.BUILD_URL}) started"
              }
          }
      }

      stage ('Init toolchain') {
          steps {
              script {
                archs = []

                if( params.BUILD_X64 ) {
                  archs.add( 'x64' )
                }

                if( params.BUILD_X86 ) {
                  archs.add( 'x86' )
                }

                if( params.BUILD_ARM64 ) {
                  archs.add( 'arm64' )
                }

                do_init(archs)
              }
          }
      }

      stage ('Build KiCad') {
          steps {
              script {
                do_build(archs_to_build)
              }
          }
      }

      stage ('Package Lite') {
          when {
              expression {
                  return train == 'nightly' || train == 'testing';
              }
          }
          steps {
              script {
                do_package(archs_to_pack, true)
              }
              dir (".out") {
                archiveArtifacts allowEmptyArchive: false, artifacts: 'kicad*.exe', caseSensitive: true, defaultExcludes: true, fingerprint: true, onlyIfSuccessful: true
                archiveArtifacts allowEmptyArchive: false, artifacts: 'commit-hash', caseSensitive: true, defaultExcludes: true, fingerprint: true, onlyIfSuccessful: true
                bat "DEL /Q /F \"kicad*-lite.exe\"" 
              }
          }
      }

      stage ('Package Full') {
        when {
            expression {
                return !params.LITE_PKG_ONLY
            }
        }
        steps {
            script {
              do_package(archs_to_pack, false)
            }
            dir (".out") {
              archiveArtifacts allowEmptyArchive: false, artifacts: 'kicad*.exe', caseSensitive: true, defaultExcludes: true, fingerprint: true, onlyIfSuccessful: true
              archiveArtifacts allowEmptyArchive: false, artifacts: 'kicad*-pdbs.zip', caseSensitive: true, defaultExcludes: true, fingerprint: true, onlyIfSuccessful: true
              archiveArtifacts allowEmptyArchive: false, artifacts: 'kicad*-sentry.zip', caseSensitive: true, defaultExcludes: true, fingerprint: true, onlyIfSuccessful: true
              archiveArtifacts allowEmptyArchive: false, artifacts: 'kicad*-sentry-src.zip', caseSensitive: true, defaultExcludes: true, fingerprint: true, onlyIfSuccessful: true
              archiveArtifacts allowEmptyArchive: false, artifacts: 'commit-hash', caseSensitive: true, defaultExcludes: true, fingerprint: true, onlyIfSuccessful: true
              bat "DEL /Q /F \"kicad*.exe\"" 
              bat "DEL /Q /F \"kicad*.zip\"" 
            }
        }
      }
    }
    
    post {
      always {
          script {
                // to get mailer to behave well
                if (currentBuild.result == null) {
                    currentBuild.result = 'SUCCESS'
                }
          }
          step([$class: 'Mailer',
                notifyEveryUnstableBuild: true,
                recipients: "ci@kicad.org",
                sendToIndividuals: false])
          script {
            def status = currentBuild.result
            def emoji = status == 'SUCCESS' ? ':check:' : (status == 'FAILURE' ? ':cross_mark:' : ':warning:')
            def duration = currentBuild.durationString.replace(' and counting', '')
            zulipSend stream: 'jenkins',
                      message: "${emoji} **${params.BUILD_CONFIG}** — Build [#${env.BUILD_NUMBER}](${env.BUILD_URL}) ${status} (${duration})"
          }
        }
    }
}
